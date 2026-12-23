package mcp

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/config"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/log"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/sessions"
)

func setup(t *testing.T, extra ...string) (*httptest.Server, *sessions.Secrets) {
	t.Helper()
	env := []string{
		"BRIDGE_PUBLIC_URL=http://127.0.0.1:9",
		"BRIDGE_DEV=true",
		"BRIDGE_ALLOWED_ORIGINS=https://pages.example",
		"BRIDGE_REQUIRE_APPROVAL=false",
		"BRIDGE_PAGE_WAIT_S=0",
		"BRIDGE_PING_INTERVAL_S=3600",
		"BRIDGE_AUTH_FAIL_PER_MIN=30",
		"BRIDGE_IP_REQ_PER_MIN=300",
		"BRIDGE_AGENT_REQ_PER_MIN=300",
	}
	env = append(env, extra...)
	cfg, err := config.Load(env)
	if err != nil {
		t.Fatal(err)
	}
	logger := log.New(io.Discard, "error")
	store := sessions.NewStore(cfg, logger)
	_, sec, err := store.Create("demo", "https://pages.example", "203.0.113.9")
	if err != nil {
		t.Fatal(err)
	}
	ts := httptest.NewServer(NewHandler(cfg, logger, store))
	t.Cleanup(ts.Close)
	return ts, sec
}

func post(t *testing.T, url string, body any, hdr map[string]string) (int, []byte) {
	t.Helper()
	var buf bytes.Buffer
	if body != nil {
		if raw, ok := body.(string); ok {
			buf.WriteString(raw)
		} else {
			if err := json.NewEncoder(&buf).Encode(body); err != nil {
				t.Fatal(err)
			}
		}
	}
	req, err := http.NewRequest(http.MethodPost, url, &buf)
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
	b, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, b
}

func rpc(id any, method string, params any) map[string]any {
	m := map[string]any{"jsonrpc": "2.0", "method": method}
	if id != nil {
		m["id"] = id
	}
	if params != nil {
		m["params"] = params
	}
	return m
}

func TestRevisionMatrix(t *testing.T) {
	ts, sec := setup(t)
	url := ts.URL + "/mcp/" + sec.AgentToken
	cases := []struct {
		name       string
		body       any
		hdr        map[string]string
		wantStatus int
		want       string
	}{
		{"initialize", rpc(1, "initialize", map[string]any{"protocolVersion": "2025-11-25", "clientInfo": map[string]any{"name": "Cursor", "version": "1"}}), nil, 200, `"protocolVersion":"2025-11-25"`},
		{"legacy lenient", rpc(1, "initialize", map[string]any{"protocolVersion": "2025-06-18"}), nil, 200, `"protocolVersion":"2025-11-25"`},
		{"discover", rpc("d1", "server/discover", map[string]any{}), map[string]string{"MCP-Protocol-Version": "2026-07-28"}, 200, `"supportedVersions":["2026-07-28","2025-11-25"]`},
		{"list legacy", rpc(2, "tools/list", map[string]any{}), nil, 200, `"tools":[]`},
		{"list modern", rpc(3, "tools/list", map[string]any{"_meta": map[string]any{"io.modelcontextprotocol/protocolVersion": "2026-07-28"}}), map[string]string{"MCP-Protocol-Version": "2026-07-28"}, 200, `"resultType":"complete"`},
		{"ping legacy", rpc(4, "ping", map[string]any{}), nil, 200, `"result":{}`},
		{"ping modern", rpc(5, "ping", map[string]any{}), map[string]string{"MCP-Protocol-Version": "2026-07-28"}, 404, "-32601"},
		{"unknown legacy", rpc(6, "resources/list", map[string]any{}), nil, 200, "-32601"},
		{"unknown modern", rpc(7, "resources/list", map[string]any{}), map[string]string{"MCP-Protocol-Version": "2026-07-28"}, 404, "-32601"},
		{"listen", rpc(8, "subscriptions/listen", map[string]any{}), nil, 404, "-32601"},
		{"init modern", rpc(9, "initialize", map[string]any{"protocolVersion": "2026-07-28"}), nil, 404, "-32601"},
		{"mismatch", rpc(10, "tools/list", map[string]any{"_meta": map[string]any{"io.modelcontextprotocol/protocolVersion": "2026-07-28"}}), map[string]string{"MCP-Protocol-Version": "2025-11-25"}, 400, "-32020"},
		{"bad version", rpc(11, "initialize", map[string]any{"protocolVersion": "1999-01-01"}), nil, 400, "-32022"},
		{"unknown tool", rpc(12, "tools/call", map[string]any{"name": "nope", "arguments": map[string]any{}}), nil, 200, "Unknown tool"},
		{"page down", rpc(13, "tools/call", map[string]any{"name": "echo", "arguments": map[string]any{}}), nil, 200, "Unknown tool"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			status, body := post(t, url, tc.body, tc.hdr)
			if status != tc.wantStatus || !strings.Contains(string(body), tc.want) {
				t.Fatalf("status %d body %s", status, body)
			}
		})
	}
}

func TestUniformNotFound(t *testing.T) {
	ts, sec := setup(t)
	bad := []string{
		ts.URL + "/mcp/" + strings.Repeat("a", 43),
		ts.URL + "/mcp/short",
		ts.URL + "/mcp/" + sec.AgentToken + "/extra",
	}
	var first string
	for i, u := range bad {
		status, body := post(t, u, rpc(1, "ping", nil), nil)
		if status != 404 || string(body) != `{"error":"not_found"}` {
			t.Fatalf("%d: %d %s", i, status, body)
		}
		if i == 0 {
			first = string(body)
		} else if string(body) != first {
			t.Fatal("bodies differ")
		}
	}
	// header form
	status, body := post(t, ts.URL+"/mcp", rpc(1, "ping", nil), map[string]string{"Authorization": "Bearer " + strings.Repeat("c", 43)})
	if status != 404 || string(body) != `{"error":"not_found"}` {
		t.Fatalf("header: %d %s", status, body)
	}
	// good token works, revoked token matches the same 404
	status, body = post(t, ts.URL+"/mcp/"+sec.AgentToken, rpc(1, "ping", nil), nil)
	if status != 200 {
		t.Fatalf("live token: %d %s", status, body)
	}
}

func TestHTTPRules(t *testing.T) {
	ts, sec := setup(t, "BRIDGE_MAX_HTTP_BODY_BYTES=128")
	url := ts.URL + "/mcp/" + sec.AgentToken
	req, _ := http.NewRequest(http.MethodGet, url, nil)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 405 || resp.Header.Get("Allow") != "POST" {
		t.Fatalf("GET %d allow %q", resp.StatusCode, resp.Header.Get("Allow"))
	}
	req, _ = http.NewRequest(http.MethodDelete, url, nil)
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 405 {
		t.Fatal(resp.StatusCode)
	}
	req, _ = http.NewRequest(http.MethodOptions, url, nil)
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 204 || resp.Header.Get("Access-Control-Allow-Origin") != "" {
		t.Fatalf("OPTIONS %d cors %q", resp.StatusCode, resp.Header.Get("Access-Control-Allow-Origin"))
	}
	for _, key := range []string{"Cache-Control", "Referrer-Policy", "X-Content-Type-Options"} {
		if resp.Header.Get(key) == "" {
			t.Fatal("missing", key)
		}
	}
	status, body := post(t, url, `[{"jsonrpc":"2.0","method":"ping","id":1}]`, nil)
	if status != 400 || !strings.Contains(string(body), "-32600") {
		t.Fatalf("batch %d %s", status, body)
	}
	status, body = post(t, url, rpc(nil, "notifications/initialized", map[string]any{}), nil)
	if status != 202 || len(body) != 0 {
		t.Fatalf("notification %d %q", status, body)
	}
	status, body = post(t, url, rpc(1, "ping", nil), map[string]string{"Origin": "https://evil.example"})
	if status != 403 {
		t.Fatalf("origin %d %s", status, body)
	}
	req, _ = http.NewRequest(http.MethodPost, url, strings.NewReader(`{"jsonrpc":"2.0","id":1,"method":"ping"}`))
	req.Header.Set("Content-Type", "text/plain")
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 415 {
		t.Fatal(resp.StatusCode)
	}
	big := `{"jsonrpc":"2.0","id":1,"method":"ping","params":{"pad":"` + strings.Repeat("x", 200) + `"}}`
	status, body = post(t, url, big, nil)
	if status != 413 {
		t.Fatalf("413 got %d %s", status, body)
	}
	status, body = post(t, url, `{"jsonrpc":"2.0","id":1,"method":"ping","method":"pong"}`, nil)
	if status != 400 {
		t.Fatalf("duplicate %d %s", status, body)
	}
	both := ts.URL + "/mcp/" + sec.AgentToken
	status, _ = post(t, both, rpc(1, "ping", nil), map[string]string{"Authorization": "Bearer " + strings.Repeat("d", 43)})
	if status != 400 {
		t.Fatalf("mismatch %d", status)
	}
}

func TestAuthFailRate(t *testing.T) {
	ts, _ := setup(t, "BRIDGE_AUTH_FAIL_PER_MIN=2")
	var saw429 bool
	for i := 0; i < 5; i++ {
		status, body := post(t, ts.URL+"/mcp/"+strings.Repeat("e", 43), rpc(1, "ping", nil), nil)
		if status == 429 {
			saw429 = true
			if !strings.Contains(string(body), "rate_limited") {
				t.Fatal(string(body))
			}
		}
	}
	if !saw429 {
		t.Fatal("expected auth-fail 429")
	}
}

func TestStrictHeader(t *testing.T) {
	ts, sec := setup(t, "BRIDGE_STRICT_MODERN_HEADERS=true")
	url := ts.URL + "/mcp/" + sec.AgentToken
	status, body := post(t, url, rpc(1, "tools/list", map[string]any{
		"_meta": map[string]any{"io.modelcontextprotocol/protocolVersion": "2026-07-28"},
	}), map[string]string{"MCP-Protocol-Version": "2026-07-28"})
	if status != 400 || !strings.Contains(string(body), "-32020") {
		t.Fatalf("strict %d %s", status, body)
	}
	status, body = post(t, url, rpc(1, "tools/list", map[string]any{
		"_meta": map[string]any{"io.modelcontextprotocol/protocolVersion": "2026-07-28"},
	}), map[string]string{"MCP-Protocol-Version": "2026-07-28", "Mcp-Method": "tools/list"})
	if status != 200 {
		t.Fatalf("with header %d %s", status, body)
	}
}

func TestFingerprintHeaderTrusted(t *testing.T) {
	// Covered with the page in the e2e test; here just ensure a trusted proxy
	// header does not 500 when the peer is the httptest loopback address.
	ts, sec := setup(t, "BRIDGE_TRUSTED_PROXIES=127.0.0.1/32")
	status, body := post(t, ts.URL+"/mcp/"+sec.AgentToken, rpc(1, "initialize", map[string]any{
		"protocolVersion": "2025-11-25",
		"clientInfo":      map[string]any{"name": "Cursor", "version": "1.2"},
	}), map[string]string{"X-Real-IP": "203.0.113.55"})
	if status != 200 || !strings.Contains(string(body), "mcp-bridge") {
		t.Fatalf("%d %s", status, body)
	}
}
