package e2e_test

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/bridge"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/config"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/log"
)

func start(t *testing.T, extra ...string) (*httptest.Server, *bridge.Server, *bytes.Buffer) {
	t.Helper()
	env := []string{
		"BRIDGE_PUBLIC_URL=http://127.0.0.1:9",
		"BRIDGE_DEV=true",
		"BRIDGE_ALLOWED_ORIGINS=https://pages.example",
		"BRIDGE_REQUIRE_APPROVAL=true",
		"BRIDGE_AGENT_URL_TOKEN=true",
		"BRIDGE_PING_INTERVAL_S=3600",
		"BRIDGE_PAGE_WAIT_S=1",
		"BRIDGE_CALL_TIMEOUT_S=3",
		"BRIDGE_APPROVAL_HOLD_S=2",
		"BRIDGE_APPROVAL_TIMEOUT_S=4",
		"BRIDGE_HELLO_TIMEOUT_S=2",
		"BRIDGE_MAX_SESSIONS=4",
		"BRIDGE_MAX_SESSIONS_PER_IP=4",
		"BRIDGE_MAX_FRAME_BYTES=4096",
		"BRIDGE_AUTH_FAIL_PER_MIN=50",
		"BRIDGE_IP_REQ_PER_MIN=500",
		"BRIDGE_AGENT_REQ_PER_MIN=500",
		"BRIDGE_TRUSTED_PROXIES=127.0.0.1/32",
	}
	env = append(env, extra...)
	cfg, err := config.Load(env)
	if err != nil {
		t.Fatal(err)
	}
	var buf bytes.Buffer
	logger := log.New(&buf, "debug")
	srv, err := bridge.New(cfg, logger)
	if err != nil {
		t.Fatal(err)
	}
	srv.StartSweeper(t.Context(), 50*time.Millisecond)
	ts := httptest.NewServer(srv)
	t.Cleanup(func() {
		srv.Shutdown()
		ts.Close()
	})
	return ts, srv, &buf
}

func dial(t *testing.T, ts *httptest.Server, origin string) *websocket.Conn {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	t.Cleanup(cancel)
	u := "ws" + strings.TrimPrefix(ts.URL, "http") + "/page"
	conn, resp, err := websocket.Dial(ctx, u, &websocket.DialOptions{
		Subprotocols: []string{"bridge.v1"},
		HTTPHeader:   http.Header{"Origin": []string{origin}},
	})
	if err != nil {
		if resp != nil {
			b, _ := io.ReadAll(resp.Body)
			t.Fatalf("dial: %v body %s", err, b)
		}
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close(websocket.StatusNormalClosure, "") })
	return conn
}

func readMsg(t *testing.T, conn *websocket.Conn) map[string]any {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	_, data, err := conn.Read(ctx)
	if err != nil {
		t.Fatal(err)
	}
	var m map[string]any
	if err := json.Unmarshal(data, &m); err != nil {
		t.Fatal(err, string(data))
	}
	return m
}

func writeMsg(t *testing.T, conn *websocket.Conn, v any) {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	if err := conn.Write(ctx, websocket.MessageText, b); err != nil {
		t.Fatal(err)
	}
}

func postRPC(t *testing.T, url string, body any, hdr map[string]string) (int, map[string]any) {
	t.Helper()
	b, _ := json.Marshal(body)
	req, err := http.NewRequest(http.MethodPost, url, bytes.NewReader(b))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	for k, v := range hdr {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	var m map[string]any
	_ = json.Unmarshal(raw, &m)
	if m == nil {
		m = map[string]any{"_raw": string(raw)}
	}
	return resp.StatusCode, m
}

func TestRoundTrip(t *testing.T) {
	ts, _, logs := start(t)
	conn := dial(t, ts, "https://pages.example")
	writeMsg(t, conn, map[string]any{
		"type": "hello", "proto": 1, "app": "synth-demo",
		"client": map[string]string{"name": "@enigmacurry/mcp-bridge-client", "version": "0.1.0"},
	})
	welcome := readMsg(t, conn)
	if welcome["type"] != "welcome" || welcome["resumed"] != false {
		t.Fatalf("welcome: %#v", welcome)
	}
	token := welcome["agent_token"].(string)
	pageSecret := welcome["page_secret"].(string)
	sid := welcome["sid"].(string)
	t.Logf("page registered sid=%s state=%s", sid, welcome["state"])
	if !strings.Contains(welcome["agent_url"].(string), "/mcp/"+token) {
		t.Fatal(welcome["agent_url"])
	}
	writeMsg(t, conn, map[string]any{
		"type": "tools.set",
		"tools": []any{map[string]any{
			"name": "echo", "description": "Echo text back to the agent.",
			"inputSchema": map[string]any{"type": "object", "properties": map[string]any{"text": map[string]any{"type": "string"}}, "required": []string{"text"}},
		}},
	})
	ok := readMsg(t, conn)
	if ok["type"] != "tools.ok" || ok["count"].(float64) != 1 {
		t.Fatalf("tools.ok: %#v", ok)
	}

	url := ts.URL + "/mcp/" + token
	type result struct {
		status int
		body   map[string]any
	}
	out := make(chan result, 1)
	go func() {
		status, body := postRPC(t, url, map[string]any{
			"jsonrpc": "2.0", "id": 1, "method": "initialize",
			"params": map[string]any{"protocolVersion": "2025-11-25", "clientInfo": map[string]any{"name": "Cursor", "version": "1.0"}},
		}, map[string]string{"User-Agent": "Cursor/1.0", "X-Real-IP": "203.0.113.55"})
		out <- result{status, body}
	}()
	req := readMsg(t, conn)
	if req["type"] != "agent.request" {
		t.Fatalf("expected agent.request, got %#v", req)
	}
	agent := req["agent"].(map[string]any)
	if agent["ip_prefix"] != "203.0.113.0/24" || agent["client_name"] != "cursor" {
		t.Fatalf("fingerprint summary: %#v", agent)
	}
	t.Logf("agent requested approval client=%s network=%s", agent["client_name"], agent["ip_prefix"])
	writeMsg(t, conn, map[string]any{"type": "approve", "request_id": req["request_id"]})
	statusMsg := readMsg(t, conn)
	if statusMsg["type"] != "agent.status" || statusMsg["event"] != "approved" {
		t.Fatalf("status: %#v", statusMsg)
	}
	t.Log("fake agent approved")
	initRes := <-out
	if initRes.status != 200 {
		t.Fatalf("initialize: %d %#v", initRes.status, initRes.body)
	}
	res := initRes.body["result"].(map[string]any)
	if res["protocolVersion"] != "2025-11-25" {
		t.Fatal(res)
	}

	status, listed := postRPC(t, url, map[string]any{"jsonrpc": "2.0", "id": 2, "method": "tools/list"}, map[string]string{"User-Agent": "Cursor/1.0", "X-Real-IP": "203.0.113.55"})
	if status != 200 {
		t.Fatal(listed)
	}
	tools := listed["result"].(map[string]any)["tools"].([]any)
	if len(tools) != 1 || tools[0].(map[string]any)["name"] != "echo" {
		t.Fatal(listed)
	}

	callOut := make(chan result, 1)
	go func() {
		status, body := postRPC(t, url, map[string]any{
			"jsonrpc": "2.0", "id": 3, "method": "tools/call",
			"params": map[string]any{"name": "echo", "arguments": map[string]any{"text": "hello"}},
		}, map[string]string{"User-Agent": "Cursor/1.0", "X-Real-IP": "203.0.113.55"})
		callOut <- result{status, body}
	}()
	call := readMsg(t, conn)
	if call["type"] != "call" || call["name"] != "echo" {
		t.Fatalf("call: %#v", call)
	}
	args := call["arguments"].(map[string]any)
	if args["text"] != "hello" {
		t.Fatal(args)
	}
	writeMsg(t, conn, map[string]any{
		"type": "result", "id": call["id"],
		"result": map[string]any{"content": []any{map[string]any{"type": "text", "text": "echo:hello"}}, "isError": false},
	})
	got := <-callOut
	if got.status != 200 {
		t.Fatalf("tools/call %d %#v", got.status, got.body)
	}
	content := got.body["result"].(map[string]any)["content"].([]any)
	if content[0].(map[string]any)["text"] != "echo:hello" {
		t.Fatal(got.body)
	}
	t.Log("tool call round-tripped")

	// header-authenticated modern discover from the same fingerprint
	status, disc := postRPC(t, ts.URL+"/mcp", map[string]any{
		"jsonrpc": "2.0", "id": "d", "method": "server/discover",
	}, map[string]string{
		"Authorization":        "Bearer " + token,
		"MCP-Protocol-Version": "2026-07-28",
		"Mcp-Method":           "server/discover",
		"User-Agent":           "Cursor/1.0",
		"X-Real-IP":            "203.0.113.55",
	})
	if status != 200 {
		t.Fatalf("discover %d %#v", status, disc)
	}

	// rotate kills the old token
	writeMsg(t, conn, map[string]any{"type": "rotate"})
	rotated := readMsg(t, conn)
	if rotated["type"] != "rotated" {
		t.Fatal(rotated)
	}
	newToken := rotated["agent_token"].(string)
	status, _ = postRPC(t, ts.URL+"/mcp/"+token, map[string]any{"jsonrpc": "2.0", "id": 1, "method": "ping"}, nil)
	if status != 404 {
		t.Fatalf("old token status %d", status)
	}
	// new token needs approval again; deny it
	denied := make(chan int, 1)
	go func() {
		st, _ := postRPC(t, ts.URL+"/mcp/"+newToken, map[string]any{
			"jsonrpc": "2.0", "id": 9, "method": "ping",
			"params": map[string]any{"clientInfo": map[string]any{"name": "Other", "version": "1"}},
		}, map[string]string{"User-Agent": "OtherAgent/9", "X-Real-IP": "198.51.100.20"})
		denied <- st
	}()
	again := readMsg(t, conn)
	if again["type"] != "agent.request" {
		t.Fatalf("after rotate: %#v", again)
	}
	writeMsg(t, conn, map[string]any{"type": "deny", "request_id": again["request_id"]})
	if st := <-denied; st != 200 {
		t.Fatal(st)
	}
	t.Log("second fingerprint denied")

	// resume keeps the new token
	conn.Close(websocket.StatusNormalClosure, "bye")
	time.Sleep(50 * time.Millisecond)
	conn2 := dial(t, ts, "https://pages.example")
	writeMsg(t, conn2, map[string]any{
		"type": "hello", "proto": 1, "app": "synth-demo",
		"resume": map[string]string{"sid": sid, "page_secret": pageSecret},
	})
	resumed := readMsg(t, conn2)
	if resumed["type"] != "welcome" || resumed["resumed"] != true || resumed["agent_token"] != newToken {
		t.Fatalf("resume: %#v", resumed)
	}
	t.Log("page resumed with the same agent token")

	writeMsg(t, conn2, map[string]any{"type": "revoke"})
	closed := readMsg(t, conn2)
	if closed["type"] != "closed" || closed["reason"] != "revoked" {
		t.Fatalf("closed: %#v", closed)
	}
	status, body := postRPC(t, ts.URL+"/mcp/"+newToken, map[string]any{"jsonrpc": "2.0", "id": 1, "method": "ping"}, nil)
	if status != 404 || body["_raw"] != nil && !strings.Contains(body["_raw"].(string), "not_found") && body["error"] != "not_found" {
		t.Fatalf("revoked %d %#v", status, body)
	}

	text := logs.String()
	for _, secret := range []string{token, newToken, pageSecret} {
		if strings.Contains(text, secret) {
			t.Fatalf("log leaked a secret:\n%s", text)
		}
	}
	if strings.Contains(text, "/mcp/"+token) {
		t.Fatal("path not redacted")
	}
}

func TestPageRefusals(t *testing.T) {
	ts, _, _ := start(t, "BRIDGE_MAX_SESSIONS=1", "BRIDGE_MAX_FRAME_BYTES=128")
	// bad protocol
	req, _ := http.NewRequest(http.MethodGet, ts.URL+"/page", nil)
	req.Header.Set("Origin", "https://pages.example")
	req.Header.Set("Connection", "Upgrade")
	req.Header.Set("Upgrade", "websocket")
	req.Header.Set("Sec-WebSocket-Version", "13")
	req.Header.Set("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ==")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	b, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != 426 || !strings.Contains(string(b), "unsupported_protocol") {
		t.Fatalf("426: %d %s", resp.StatusCode, b)
	}
	// bad origin
	ctx := t.Context()
	_, resp, err = websocket.Dial(ctx, "ws"+strings.TrimPrefix(ts.URL, "http")+"/page", &websocket.DialOptions{
		Subprotocols: []string{"bridge.v1"},
		HTTPHeader:   http.Header{"Origin": []string{"https://evil.example"}},
	})
	if err == nil {
		t.Fatal("expected origin refusal")
	}
	if resp == nil || resp.StatusCode != 403 {
		t.Fatalf("origin status %v", resp)
	}
	// one session then 429
	conn := dial(t, ts, "https://pages.example")
	writeMsg(t, conn, map[string]any{"type": "hello", "proto": 1, "app": "demo"})
	_ = readMsg(t, conn)
	_, resp, err = websocket.Dial(ctx, "ws"+strings.TrimPrefix(ts.URL, "http")+"/page", &websocket.DialOptions{
		Subprotocols: []string{"bridge.v1"},
		HTTPHeader:   http.Header{"Origin": []string{"https://pages.example"}},
	})
	if resp == nil || resp.StatusCode != 429 {
		t.Fatalf("cap: %v %v", err, resp)
	}
	// binary + duplicate key + oversize on a fresh server
	ts2, _, _ := start(t, "BRIDGE_MAX_FRAME_BYTES=128")
	c2 := dial(t, ts2, "https://pages.example")
	writeMsg(t, c2, map[string]any{"type": "hello", "proto": 1, "app": "demo"})
	_ = readMsg(t, c2)
	ctx2, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	if err := c2.Write(ctx2, websocket.MessageBinary, []byte{1, 2, 3}); err != nil {
		t.Fatal(err)
	}
	_, _, err = c2.Read(ctx2)
	if websocket.CloseStatus(err) != websocket.StatusUnsupportedData && err == nil {
		t.Fatalf("binary close: %v", err)
	}

	c3 := dial(t, ts2, "https://pages.example")
	writeMsg(t, c3, map[string]any{"type": "hello", "proto": 1, "app": "demo"})
	_ = readMsg(t, c3)
	if err := c3.Write(ctx2, websocket.MessageText, []byte(`{"type":"tools.set","type":"nope","tools":[]}`)); err != nil {
		t.Fatal(err)
	}
	dup := readMsg(t, c3)
	if dup["code"] != "protocol_error" {
		t.Fatalf("duplicate: %#v", dup)
	}

	c4 := dial(t, ts2, "https://pages.example")
	writeMsg(t, c4, map[string]any{"type": "hello", "proto": 1, "app": "demo"})
	_ = readMsg(t, c4)
	_ = c4.Write(ctx2, websocket.MessageText, bytes.Repeat([]byte("a"), 400))
	_, _, err = c4.Read(ctx2)
	if websocket.CloseStatus(err) != websocket.StatusMessageTooBig && err == nil {
		t.Fatalf("oversize: %v", err)
	}
}

func TestHealthz(t *testing.T) {
	ts, _, _ := start(t)
	resp, err := http.Get(ts.URL + "/healthz")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		t.Fatal(resp.StatusCode)
	}
	resp, err = http.Get(ts.URL + "/nope")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != 404 || string(b) != `{"error":"not_found"}` {
		t.Fatalf("%d %s", resp.StatusCode, b)
	}
	var once sync.Once
	once.Do(func() {})
}

func TestLoopbackPageOrigin(t *testing.T) {
	pageURL := func(ts *httptest.Server) string {
		return "ws" + strings.TrimPrefix(ts.URL, "http") + "/page"
	}
	dialOrigin := func(ts *httptest.Server, origin string) (*websocket.Conn, *http.Response, error) {
		return websocket.Dial(t.Context(), pageURL(ts), &websocket.DialOptions{
			Subprotocols: []string{"bridge.v1"},
			HTTPHeader:   http.Header{"Origin": []string{origin}},
		})
	}
	off, _, _ := start(t)
	if conn, resp, err := dialOrigin(off, "http://127.0.0.1:43210"); err == nil {
		conn.Close(websocket.StatusNormalClosure, "")
		t.Fatal("loopback should be refused when the flag is off")
	} else if resp == nil || resp.StatusCode != http.StatusForbidden {
		t.Fatalf("flag off: %v status %v", err, resp)
	}

	on, _, _ := start(t, "BRIDGE_ALLOW_LOOPBACK_ORIGINS=true")
	conn, _, err := dialOrigin(on, "http://localhost:5500")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close(websocket.StatusNormalClosure, "") })
	writeMsg(t, conn, map[string]any{"type": "hello", "proto": 1, "app": "local-demo"})
	if welcome := readMsg(t, conn); welcome["type"] != "welcome" {
		t.Fatalf("welcome: %#v", welcome)
	}
	if _, resp, err := dialOrigin(on, "https://127.0.0.1:5500"); err == nil {
		t.Fatal("https loopback must stay on the exact allowlist")
	} else if resp == nil || resp.StatusCode != http.StatusForbidden {
		t.Fatalf("https loopback: %v status %v", err, resp)
	}
}
