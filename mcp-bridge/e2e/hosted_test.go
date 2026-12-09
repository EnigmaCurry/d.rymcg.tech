package e2e_test

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/bridge"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/config"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/hosted"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/invite"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/log"
)

func TestHostedPool(t *testing.T) {
	seed, pub, err := invite.GenerateKey()
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	keyPath := filepath.Join(dir, "invite.key")
	if err := os.WriteFile(keyPath, seed, 0o600); err != nil {
		t.Fatal(err)
	}
	dbPath := filepath.Join(dir, "hosted.db")
	secret := "worker-secret"
	sum := sha256.Sum256([]byte(secret))
	model := scriptedModel(t)
	base := startHosted(t, dbPath, pub, hex.EncodeToString(sum[:]))
	worker := startWorker(t, base.workerURL, secret, model.URL)
	defer worker.Process.Kill()

	tok := mint(t, keyPath, "synth", "50k", "40", "30")
	page, welcome := connectPage(t, base.pageURL, "synth")
	_ = welcome
	mark := page.mark()
	writeMsg(t, page.conn, map[string]any{"type": "hosted.request", "invite": tok})
	accepted := page.waitAfter(t, "hosted.accepted", mark)
	redemption, _ := accepted["redemption_secret"].(string)
	if redemption == "" {
		t.Fatal("missing redemption secret")
	}
	page.waitState(t, "running")
	mark = page.mark()
	writeMsg(t, page.conn, map[string]any{"type": "chat.user", "id": "u-1", "text": "please echo"})
	chat := page.waitAfter(t, "chat.agent", mark)
	if !strings.Contains(chat["text"].(string), "echoed") {
		t.Fatalf("chat: %#v", chat)
	}
	t.Log("hosted agent redeemed and answered")

	other, _ := connectPage(t, base.pageURL, "synth")
	omark := other.mark()
	writeMsg(t, other.conn, map[string]any{"type": "hosted.request", "invite": tok})
	denied := other.waitAfter(t, "hosted.error", omark)
	if denied["code"] != "redeemed" && denied["code"] != "busy" {
		t.Fatalf("copied link: %#v", denied)
	}
	if denied["code"] == "busy" {
		writeMsg(t, page.conn, map[string]any{"type": "hosted.cancel"})
		page.waitState(t, "cancelled")
		omark = other.mark()
		writeMsg(t, other.conn, map[string]any{"type": "hosted.request", "invite": tok})
		denied = other.waitAfter(t, "hosted.error", omark)
	}
	if denied["code"] != "redeemed" {
		t.Fatalf("copied link after idle: %#v", denied)
	}
	t.Log("copied invite rejected")

	base.close()
	base = startHosted(t, dbPath, pub, hex.EncodeToString(sum[:]))
	worker.Process.Kill()
	_ = worker.Wait()
	worker = startWorker(t, base.workerURL, secret, model.URL)
	defer worker.Process.Kill()
	again, _ := connectPage(t, base.pageURL, "synth")
	amark := again.mark()
	writeMsg(t, again.conn, map[string]any{"type": "hosted.request", "invite": tok, "redemption_secret": redemption})
	resumed := again.waitAfter(t, "hosted.accepted", amark)
	if _, ok := resumed["redemption_secret"]; ok {
		t.Fatal("restart must not mint a second secret")
	}
	t.Log("redeemed invite survived restart")

	db, err := hosted.Open(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	jti := jtiOf(t, tok)
	if err := db.Revoke(jti, "test", time.Now()); err != nil {
		t.Fatal(err)
	}
	db.Close()
	writeMsg(t, again.conn, map[string]any{"type": "hosted.cancel"})
	amark = again.mark()
	writeMsg(t, again.conn, map[string]any{"type": "hosted.request", "invite": tok, "redemption_secret": redemption})
	revoked := again.waitAfter(t, "hosted.error", amark)
	if revoked["code"] != "revoked" && revoked["code"] != "busy" {
		t.Fatalf("revoke: %#v", revoked)
	}
}

func TestHostedBudget(t *testing.T) {
	seed, pub, err := invite.GenerateKey()
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	keyPath := filepath.Join(dir, "invite.key")
	if err := os.WriteFile(keyPath, seed, 0o600); err != nil {
		t.Fatal(err)
	}
	dbPath := filepath.Join(dir, "hosted.db")
	secret := "worker-secret"
	sum := sha256.Sum256([]byte(secret))
	model := scriptedModel(t)
	base := startHosted(t, dbPath, pub, hex.EncodeToString(sum[:]))
	defer base.close()
	worker := startWorker(t, base.workerURL, secret, model.URL)
	defer worker.Process.Kill()
	tok := mint(t, keyPath, "synth", "1", "0", "0")
	page, _ := connectPage(t, base.pageURL, "synth")
	writeMsg(t, page.conn, map[string]any{"type": "hosted.request", "invite": tok})
	if acc := page.wait(t, "hosted.accepted"); acc["redemption_secret"] == nil {
		t.Fatal(acc)
	}
	writeMsg(t, page.conn, map[string]any{"type": "chat.user", "id": "u-1", "text": "spend"})
	deadline := time.Now().Add(20 * time.Second)
	for time.Now().Before(deadline) {
		for _, msg := range page.snapshot() {
			if msg["type"] == "hosted.status" && msg["state"] == "budget_exhausted" {
				t.Log("budget exhausted")
				return
			}
			if msg["type"] == "hosted.error" && msg["code"] == "budget_exhausted" {
				t.Log("budget exhausted")
				return
			}
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatalf("budget not exhausted: %#v", page.snapshot())
}

func TestBYOIgnoresPool(t *testing.T) {
	ts, _, logs := start(t)
	conn := dial(t, ts, "https://pages.example")
	writeMsg(t, conn, map[string]any{"type": "hello", "proto": 1, "app": "synth-demo"})
	welcome := readMsg(t, conn)
	if welcome["type"] != "welcome" || welcome["agent_token"] == "" {
		t.Fatal(welcome)
	}
	writeMsg(t, conn, map[string]any{"type": "hosted.request", "invite": "nope"})
	msg := readMsg(t, conn)
	if msg["type"] != "hosted.error" || msg["code"] != "hosted_disabled" {
		t.Fatalf("%#v", msg)
	}
	if strings.Contains(logs.String(), "hosted.db") {
		t.Fatal("BYO mode should not mention a ledger")
	}
}

type hostedServer struct {
	pageURL   string
	workerURL string
	close     func()
}

func startHosted(t *testing.T, dbPath string, pub []byte, workerHash string) hostedServer {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := ln.Addr().(*net.TCPAddr).Port
	cfg, err := config.Load([]string{
		"BRIDGE_DEV=true",
		"BRIDGE_PUBLIC_URL=http://127.0.0.1:9",
		"BRIDGE_ALLOWED_ORIGINS=https://pages.example",
		"BRIDGE_REQUIRE_APPROVAL=true",
		"BRIDGE_PING_INTERVAL_S=3600",
		"BRIDGE_HOSTED_POOL=true",
		"BRIDGE_INVITE_PUBKEY=" + b64(pub),
		"BRIDGE_WORKER_AUTH_HASH=" + workerHash,
		"BRIDGE_HOSTED_DB=" + dbPath,
		"BRIDGE_HOSTED_MAX_CONCURRENT=2",
		"BRIDGE_HOSTED_MAX_QUEUE=5",
	})
	if err != nil {
		t.Fatal(err)
	}
	cfg.PublicURL = "http://127.0.0.1:" + strconv.Itoa(port)
	srv, err := bridge.New(cfg, log.New(io.Discard, "info"))
	if err != nil {
		t.Fatal(err)
	}
	httpSrv := &http.Server{Handler: srv}
	go httpSrv.Serve(ln)
	srv.StartSweeper(t.Context(), time.Second)
	url := "ws://127.0.0.1:" + strconv.Itoa(port)
	return hostedServer{
		pageURL: url + "/page", workerURL: url + "/worker",
		close: func() { _ = httpSrv.Close(); srv.Shutdown() },
	}
}

func startWorker(t *testing.T, workerURL, secret, model string) *exec.Cmd {
	t.Helper()
	cmd := exec.Command("go", "run", ".")
	cmd.Dir = filepath.Join("..", "..", "mcp-agent-pool")
	cmd.Env = append(os.Environ(),
		"POOL_BRIDGE_URL="+workerURL,
		"POOL_WORKER_SECRET="+secret,
		"POOL_MODEL_BASE_URL="+model+"/v1",
		"POOL_MODEL=scripted",
		"POOL_WORKER_ID=test",
		"POOL_LISTEN=127.0.0.1:0",
	)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	return cmd
}

func scriptedModel(t *testing.T) *httptest.Server {
	t.Helper()
	var n int
	var mu sync.Mutex
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		n++
		call := n
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		if call == 1 {
			_, _ = io.WriteString(w, `{"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"call_1","type":"function","function":{"name":"echo","arguments":"{\"text\":\"hi\"}"}}]}}],"usage":{"total_tokens":5}}`)
			return
		}
		_, _ = io.WriteString(w, `{"choices":[{"message":{"role":"assistant","content":"echoed hi"}}],"usage":{"total_tokens":5}}`)
	}))
	t.Cleanup(srv.Close)
	return srv
}

type pageClient struct {
	conn *websocket.Conn
	mu   sync.Mutex
	msgs []map[string]any
}

func connectPage(t *testing.T, url, app string) (*pageClient, map[string]any) {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	conn, _, err := websocket.Dial(ctx, url, &websocket.DialOptions{
		Subprotocols: []string{"bridge.v1"},
		HTTPHeader:   http.Header{"Origin": []string{"https://pages.example"}},
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close(websocket.StatusNormalClosure, "") })
	pc := &pageClient{conn: conn}
	writeMsg(t, conn, map[string]any{"type": "hello", "proto": 1, "app": app})
	welcome := readMsg(t, conn)
	writeMsg(t, conn, map[string]any{"type": "tools.set", "tools": []any{map[string]any{
		"name": "echo", "description": "Echo text.",
		"inputSchema": map[string]any{"type": "object", "properties": map[string]any{"text": map[string]any{"type": "string"}}},
	}}})
	_ = readMsg(t, conn)
	go func() {
		for {
			_, data, err := conn.Read(t.Context())
			if err != nil {
				return
			}
			var msg map[string]any
			if json.Unmarshal(data, &msg) != nil {
				continue
			}
			if msg["type"] == "call" {
				_ = conn.Write(t.Context(), websocket.MessageText, []byte(`{"type":"result","id":"`+msg["id"].(string)+`","result":{"content":[{"type":"text","text":"echoed"}],"isError":false}}`))
			}
			pc.mu.Lock()
			pc.msgs = append(pc.msgs, msg)
			pc.mu.Unlock()
		}
	}()
	return pc, welcome
}

func (p *pageClient) mark() int {
	p.mu.Lock()
	defer p.mu.Unlock()
	return len(p.msgs)
}

func (p *pageClient) waitAfter(t *testing.T, typ string, from int) map[string]any {
	t.Helper()
	deadline := time.Now().Add(60 * time.Second)
	for time.Now().Before(deadline) {
		msgs := p.snapshot()
		if from > len(msgs) {
			from = len(msgs)
		}
		for _, msg := range msgs[from:] {
			if msg["type"] == typ {
				return msg
			}
		}
		time.Sleep(30 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for %s: %#v", typ, p.snapshot())
	return nil
}

func (p *pageClient) waitState(t *testing.T, state string) map[string]any {
	t.Helper()
	deadline := time.Now().Add(60 * time.Second)
	for time.Now().Before(deadline) {
		for _, msg := range p.snapshot() {
			if msg["type"] == "hosted.status" && msg["state"] == state {
				return msg
			}
		}
		time.Sleep(30 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for state %s: %#v", state, p.snapshot())
	return nil
}

func (p *pageClient) wait(t *testing.T, typ string) map[string]any {
	t.Helper()
	deadline := time.Now().Add(60 * time.Second)
	for time.Now().Before(deadline) {
		for _, msg := range p.snapshot() {
			if msg["type"] == typ {
				return msg
			}
		}
		time.Sleep(30 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for %s: %#v", typ, p.snapshot())
	return nil
}

func (p *pageClient) snapshot() []map[string]any {
	p.mu.Lock()
	defer p.mu.Unlock()
	out := make([]map[string]any, len(p.msgs))
	copy(out, p.msgs)
	return out
}

func mint(t *testing.T, key, app, budget, turns, minutes string) string {
	t.Helper()
	cmd := exec.Command("go", "run", "./cmd/mcp-bridge", "mint-invite", "-key", key, "-app", app, "-budget", budget, "-turns", turns, "-minutes", minutes, "-ttl", "1d")
	cmd.Dir = ".."
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("mint: %v %s", err, out)
	}
	return strings.TrimSpace(string(out))
}

func jtiOf(t *testing.T, token string) string {
	t.Helper()
	parts := strings.Split(token, ".")
	if len(parts) < 2 {
		t.Fatal(token)
	}
	raw, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		t.Fatal(err)
	}
	var c invite.Claims
	if json.Unmarshal(raw, &c) != nil || c.JTI == "" {
		t.Fatalf("jti: %s", raw)
	}
	return c.JTI
}

func b64(b []byte) string {
	return base64.RawURLEncoding.EncodeToString(b)
}
