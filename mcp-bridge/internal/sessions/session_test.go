package sessions

import (
	"bytes"
	"encoding/json"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/config"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/log"
)

func testConfig(t *testing.T) *config.Config {
	t.Helper()
	cfg, err := config.Load([]string{
		"BRIDGE_PUBLIC_URL=http://127.0.0.1:9",
		"BRIDGE_DEV=true",
		"BRIDGE_ALLOWED_ORIGINS=https://pages.example",
		"BRIDGE_REQUIRE_APPROVAL=true",
		"BRIDGE_PING_INTERVAL_S=3600",
		"BRIDGE_SESSION_TTL_S=100",
		"BRIDGE_IDLE_TIMEOUT_S=40",
		"BRIDGE_UNPAIRED_IDLE_TIMEOUT_S=10",
		"BRIDGE_PAGE_GRACE_S=5",
		"BRIDGE_PAGE_WAIT_S=0",
		"BRIDGE_CALL_TIMEOUT_S=2",
		"BRIDGE_APPROVAL_HOLD_S=1",
		"BRIDGE_APPROVAL_TIMEOUT_S=5",
		"BRIDGE_TOMBSTONE_S=1",
		"BRIDGE_MAX_SESSIONS=4",
		"BRIDGE_MAX_SESSIONS_PER_IP=2",
		"BRIDGE_MAX_INFLIGHT_CALLS=1",
	})
	if err != nil {
		t.Fatal(err)
	}
	return cfg
}

type clock struct {
	mu sync.Mutex
	t  time.Time
}

func (c *clock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *clock) Add(d time.Duration) {
	c.mu.Lock()
	c.t = c.t.Add(d)
	c.mu.Unlock()
}

type fakePage struct {
	mu     sync.Mutex
	msgs   []map[string]any
	closed int
	block  chan struct{}
}

func (f *fakePage) Send(msg any) error {
	if f.block != nil {
		<-f.block
	}
	b, err := json.Marshal(msg)
	if err != nil {
		return err
	}
	var m map[string]any
	if err := json.Unmarshal(b, &m); err != nil {
		return err
	}
	f.mu.Lock()
	f.msgs = append(f.msgs, m)
	f.mu.Unlock()
	return nil
}

func (f *fakePage) Close(code int, _ string) error {
	f.mu.Lock()
	f.closed = code
	f.mu.Unlock()
	return nil
}

func (f *fakePage) last() map[string]any {
	f.mu.Lock()
	defer f.mu.Unlock()
	if len(f.msgs) == 0 {
		return nil
	}
	return f.msgs[len(f.msgs)-1]
}

func (f *fakePage) find(typ string) map[string]any {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, m := range f.msgs {
		if m["type"] == typ {
			return m
		}
	}
	return nil
}

func newStore(t *testing.T) (*Store, *clock) {
	t.Helper()
	var buf bytes.Buffer
	st := NewStore(testConfig(t), log.New(&buf, "debug"))
	clk := &clock{t: time.Date(2026, 12, 9, 6, 0, 0, 0, time.UTC)}
	st.SetClock(clk.Now)
	return st, clk
}

func toolRaw(name, desc string) json.RawMessage {
	b, _ := json.Marshal(map[string]any{
		"name":        name,
		"description": desc,
		"inputSchema": map[string]any{
			"type": "object",
			"properties": map[string]any{
				"color": map[string]any{"type": "string"},
			},
			"required": []string{"color"},
		},
	})
	return b
}

func TestCreateLookupAndTools(t *testing.T) {
	st, _ := newStore(t)
	sess, sec, err := st.Create("demo", "https://pages.example", "203.0.113.9")
	if err != nil {
		t.Fatal(err)
	}
	if len(sec.SID) != 22 || len(sec.PageSecret) != 43 || len(sec.AgentToken) != 43 {
		t.Fatalf("lengths sid=%d page=%d token=%d", len(sec.SID), len(sec.PageSecret), len(sec.AgentToken))
	}
	if sec.PageSecret == sec.AgentToken {
		t.Fatal("secrets must differ")
	}
	if st.Lookup(sec.AgentToken) != sess {
		t.Fatal("lookup")
	}
	if st.Lookup(strings.Repeat("b", 43)) != nil {
		t.Fatal("unknown token")
	}
	page := &fakePage{}
	sess.Bind(page)
	n, hash, err := sess.SetTools([]json.RawMessage{toolRaw("echo", "Echo text.")})
	if err != nil || n != 1 || hash == "" {
		t.Fatal(n, hash, err)
	}
	if _, _, err := sess.SetTools([]json.RawMessage{toolRaw("BAD NAME", "x")}); err == nil {
		t.Fatal("expected reject")
	}
	if got := sess.Tools(); len(got) != 1 || got[0].Name != "echo" {
		t.Fatalf("previous list should remain: %+v", got)
	}
}

func TestApprovalDenyRotateRevoke(t *testing.T) {
	st, clk := newStore(t)
	sess, sec, err := st.Create("demo", "https://pages.example", "203.0.113.9")
	if err != nil {
		t.Fatal(err)
	}
	page := &fakePage{}
	sess.Bind(page)
	a1 := NewAgent("203.0.113.0/24", "Cursor", "Cursor", "1")
	done := make(chan GateResult, 1)
	go func() { done <- sess.Gate(t.Context(), a1) }()
	deadline := time.Now().Add(2 * time.Second)
	var req map[string]any
	for time.Now().Before(deadline) {
		req = page.find("agent.request")
		if req != nil {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	if req == nil {
		t.Fatal("no agent.request")
	}
	if _, err := sess.Approve(req["request_id"].(string)); err != nil {
		t.Fatal(err)
	}
	if got := <-done; got != GateOK {
		t.Fatal(got)
	}
	if sess.State() != StateApproved {
		t.Fatal(sess.State())
	}
	if sess.Gate(t.Context(), a1) != GateOK {
		t.Fatal("same fingerprint should pass")
	}
	// follow-up with empty client name matches
	anon := NewAgent("203.0.113.0/24", "Cursor", "", "")
	if sess.Gate(t.Context(), anon) != GateOK {
		t.Fatal("empty client name should match")
	}

	a2 := NewAgent("198.51.100.0/24", "Other", "Claude", "2")
	go func() { done <- sess.Gate(t.Context(), a2) }()
	time.Sleep(20 * time.Millisecond)
	req = nil
	for _, m := range snapshot(page) {
		if m["type"] == "agent.request" && m["request_id"] != nil {
			agent := m["agent"].(map[string]any)
			if agent["client_name"] == "claude" {
				req = m
			}
		}
	}
	if req == nil {
		t.Fatal("second request missing")
	}
	if _, err := sess.Approve(req["request_id"].(string)); err != nil {
		t.Fatal(err)
	}
	if got := <-done; got != GateOK {
		t.Fatal(got)
	}
	if sess.Gate(t.Context(), a1) != GateDenied {
		t.Fatal("displaced fingerprint should be denied")
	}

	next, err := st.Rotate(sess)
	if err != nil || next == sec.AgentToken {
		t.Fatal(next, err)
	}
	if st.Lookup(sec.AgentToken) != nil {
		t.Fatal("old token still valid")
	}
	if st.Lookup(next) == nil {
		t.Fatal("new token missing")
	}
	if sess.State() != StateRegistered {
		t.Fatal(sess.State())
	}
	if sess.Gate(t.Context(), a1) == GateDenied {
		t.Fatal("rotate should clear denials")
	}

	if err := st.Revoke(sess); err != nil {
		t.Fatal(err)
	}
	if st.Lookup(next) != nil {
		t.Fatal("revoked token")
	}
	if page.closed != 4001 {
		t.Fatal(page.closed)
	}
	clk.Add(2 * time.Second)
	st.Sweep()
	if _, _, err := st.Resume(sec.SID, sec.PageSecret, "demo", "https://pages.example", "203.0.113.9"); err != ErrResume {
		t.Fatalf("tombstone resume: %v", err)
	}
}

func TestDenyAndTimeout(t *testing.T) {
	st, clk := newStore(t)
	sess, _, err := st.Create("demo", "https://pages.example", "203.0.113.8")
	if err != nil {
		t.Fatal(err)
	}
	page := &fakePage{}
	sess.Bind(page)
	agent := NewAgent("203.0.113.0/24", "UA", "Grok", "1")
	done := make(chan GateResult, 1)
	go func() { done <- sess.Gate(t.Context(), agent) }()
	var id string
	for i := 0; i < 100 && id == ""; i++ {
		if m := page.find("agent.request"); m != nil {
			id = m["request_id"].(string)
		}
		time.Sleep(5 * time.Millisecond)
	}
	if err := sess.Deny(id); err != nil {
		t.Fatal(err)
	}
	if got := <-done; got != GateDenied {
		t.Fatal(got)
	}
	if sess.Gate(t.Context(), agent) != GateDenied {
		t.Fatal("denied fingerprint remembered")
	}

	sess2, _, err := st.Create("demo", "https://pages.example", "203.0.113.7")
	if err != nil {
		t.Fatal(err)
	}
	page2 := &fakePage{}
	sess2.Bind(page2)
	go func() { done <- sess2.Gate(t.Context(), agent) }()
	time.Sleep(30 * time.Millisecond)
	clk.Add(6 * time.Second)
	st.Sweep()
	if got := <-done; got != GateTimeout && got != GateAwaiting {
		t.Fatalf("timeout path got %v", got)
	}
	// The hold is real time (1s). If we already swept, Finish made it timeout.
	if sess2.State() == StatePending {
		t.Fatal("pending should clear")
	}
}

func TestTTLIdleGrace(t *testing.T) {
	st, clk := newStore(t)
	sess, sec, err := st.Create("demo", "https://pages.example", "198.51.100.4")
	if err != nil {
		t.Fatal(err)
	}
	page := &fakePage{}
	sess.Bind(page)
	sess.Unbind(page)
	again, _, err := st.Resume(sec.SID, sec.PageSecret, "demo", "https://pages.example", "198.51.100.4")
	if err != nil || again != sess {
		t.Fatal(err)
	}
	if _, _, err := st.Resume(sec.SID, "not-the-secret", "demo", "https://pages.example", "198.51.100.4"); err != ErrResume {
		t.Fatal(err)
	}
	sess.Unbind(page)
	clk.Add(6 * time.Second)
	st.Sweep()
	if sess.State() != StateExpired {
		t.Fatal(sess.State())
	}

	sess2, _, _ := st.Create("demo", "https://pages.example", "198.51.100.5")
	clk.Add(11 * time.Second)
	st.Sweep()
	if sess2.State() != StateExpired {
		t.Fatalf("unpaired: %s", sess2.State())
	}

	st3, clk3 := newStore(t)
	sess3, _, _ := st3.Create("demo", "https://pages.example", "198.51.100.6")
	sess3.MarkAgent()
	clk3.Add(41 * time.Second)
	st3.Sweep()
	if sess3.State() != StateExpired {
		t.Fatal("idle")
	}

	st4, clk4 := newStore(t)
	sess4, _, _ := st4.Create("demo", "https://pages.example", "198.51.100.7")
	sess4.MarkAgent()
	clk4.Add(101 * time.Second)
	st4.Sweep()
	if sess4.State() != StateExpired {
		t.Fatal("absolute")
	}
}

func TestCallRoundTripAndLimits(t *testing.T) {
	st, _ := newStore(t)
	st.cfg.RequireApproval = false
	sess, _, err := st.Create("demo", "https://pages.example", "203.0.113.10")
	if err != nil {
		t.Fatal(err)
	}
	page := &fakePage{}
	sess.Bind(page)
	if _, _, err := sess.SetTools([]json.RawMessage{toolRaw("echo", "Echo.")}); err != nil {
		t.Fatal(err)
	}
	page.block = make(chan struct{})
	started := make(chan struct{})
	go func() {
		close(started)
		res, err := sess.CallTool(t.Context(), "echo", []byte(`{"color":"red"}`), NewAgent("203.0.113.0/24", "UA", "Cursor", "1"))
		if err != nil || res.IsError {
			t.Errorf("call: %+v %v", res, err)
		}
	}()
	<-started
	time.Sleep(20 * time.Millisecond)
	res, err := sess.CallTool(t.Context(), "echo", []byte(`{}`), NewAgent("203.0.113.0/24", "UA", "Cursor", "1"))
	if err != nil || !res.IsError || res.Content[0].Text != MsgTooMany {
		t.Fatalf("inflight: %+v %v", res, err)
	}
	close(page.block)
	// deliver the blocked call
	time.Sleep(20 * time.Millisecond)
	msg := page.find("call")
	if msg == nil {
		t.Fatal("no call")
	}
	raw, _ := json.Marshal(map[string]any{
		"content": []map[string]string{{"type": "text", "text": "ok\x00\n"}},
		"isError": false,
	})
	sess.DeliverResult(msg["id"].(string), raw)

	_, err = sess.CallTool(t.Context(), "missing", []byte(`{}`), NewAgent("203.0.113.0/24", "UA", "Cursor", "1"))
	var pe *ProtocolError
	if err == nil || !errorAs(err, &pe) || pe.Message != "Unknown tool" {
		t.Fatal(err)
	}
	bad, err := sess.CallTool(t.Context(), "echo", []byte(`[]`), NewAgent("203.0.113.0/24", "UA", "Cursor", "1"))
	if err == nil || bad.Content != nil {
		t.Fatal("expected protocol error")
	}

	sess.Unbind(page)
	down, err := sess.CallTool(t.Context(), "echo", []byte(`{}`), NewAgent("203.0.113.0/24", "UA", "Cursor", "1"))
	if err != nil || down.Content[0].Text != MsgPageDown {
		t.Fatalf("%+v %v", down, err)
	}
}

func TestResultStripsControls(t *testing.T) {
	res, ok := parsePageResult([]byte(`{"content":[{"type":"text","text":"a\u0000b\nc"}],"isError":false}`), 1000)
	if !ok || res.Content[0].Text != "ab\nc" {
		t.Fatalf("%+v", res)
	}
	if _, ok := parsePageResult([]byte(`{"content":[{"type":"image","text":"x"}]}`), 1000); ok {
		t.Fatal("non-text should fail")
	}
}

func TestSessionCap(t *testing.T) {
	st, _ := newStore(t)
	if _, _, err := st.Create("demo", "https://pages.example", "1.1.1.1"); err != nil {
		t.Fatal(err)
	}
	if _, _, err := st.Create("demo", "https://pages.example", "1.1.1.1"); err != nil {
		t.Fatal(err)
	}
	if _, _, err := st.Create("demo", "https://pages.example", "1.1.1.1"); err != ErrSessionCap {
		t.Fatal(err)
	}
}

func snapshot(f *fakePage) []map[string]any {
	f.mu.Lock()
	defer f.mu.Unlock()
	out := make([]map[string]any, len(f.msgs))
	copy(out, f.msgs)
	return out
}

func errorAs(err error, target **ProtocolError) bool {
	pe, ok := err.(*ProtocolError)
	if ok {
		*target = pe
	}
	return ok
}
