package ws

import (
	"context"
	"encoding/json"
	"net/http"
	"time"

	"github.com/coder/websocket"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/config"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/hosted"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/httpx"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/jsonx"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/log"
)

// WorkerHandler is the outbound worker socket at /worker.
type WorkerHandler struct {
	Cfg  *config.Config
	Log  *log.Logger
	Pool *hosted.Pool
}

// ServeHTTP upgrades a worker that dials in.
func (h *WorkerHandler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if h.Pool == nil {
		httpx.NotFound(w)
		return
	}
	if r.Method != http.MethodGet {
		w.Header().Set("Allow", "GET")
		httpx.Write(w, http.StatusMethodNotAllowed, map[string]string{"error": "method_not_allowed"})
		return
	}
	if !offered(r, subprotocol) {
		httpx.Write(w, http.StatusUpgradeRequired, map[string]any{
			"error": "unsupported_protocol", "supported": []string{subprotocol},
		})
		return
	}
	conn, err := websocket.Accept(w, r, &websocket.AcceptOptions{
		Subprotocols:       []string{subprotocol},
		InsecureSkipVerify: true,
	})
	if err != nil {
		return
	}
	conn.SetReadLimit(int64(h.Cfg.MaxFrameBytes))
	p := &pipe{conn: conn, out: make(chan outFrame, 32)}
	done := make(chan struct{})
	go func() {
		p.writeLoop()
		close(done)
	}()
	defer func() {
		h.Pool.WorkerGone(p)
		select {
		case p.out <- outFrame{closeCode: 1000, closeWhy: "bye"}:
		default:
			_ = conn.Close(websocket.StatusNormalClosure, "bye")
		}
		<-done
		close(p.out)
	}()
	if !h.hello(conn, p) {
		return
	}
	h.loop(conn, p)
}

func (h *WorkerHandler) hello(conn *websocket.Conn, p *pipe) bool {
	timer := time.AfterFunc(h.Cfg.HelloTimeout, func() {
		_ = conn.Close(websocket.StatusPolicyViolation, "hello timeout")
	})
	defer timer.Stop()
	_, data, err := conn.Read(context.Background())
	if err != nil {
		return false
	}
	var msg struct {
		Type     string `json:"type"`
		WorkerID string `json:"worker_id"`
		Secret   string `json:"secret"`
	}
	if err := json.Unmarshal(data, &msg); err != nil || msg.Type != "worker.hello" || !h.Pool.WorkerHello(msg.Secret) {
		h.Log.Info("worker.rejected", map[string]any{"status": "auth"})
		_ = p.Send(map[string]any{"type": "error", "code": "bad_hello", "message": "worker auth failed", "fatal": true})
		_ = p.Close(1008, "auth")
		return false
	}
	if err := p.Send(map[string]any{"type": "worker.welcome"}); err != nil {
		return false
	}
	h.Log.Info("worker.connected", map[string]any{"status": msg.WorkerID})
	return true
}

func (h *WorkerHandler) loop(conn *websocket.Conn, p *pipe) {
	for {
		_, data, err := conn.Read(context.Background())
		if err != nil {
			return
		}
		obj, err := jsonx.ParseObject(data, 64)
		if err != nil {
			return
		}
		switch unquote(obj["type"]) {
		case "worker.ready":
			h.Pool.WorkerReady(p)
		case "job.usage":
			var msg struct {
				JobID  string `json:"job_id"`
				Tokens int    `json:"tokens"`
				Turns  int    `json:"turns"`
			}
			if json.Unmarshal(data, &msg) == nil {
				h.Pool.Usage(msg.JobID, msg.Tokens, msg.Turns)
			}
		case "chat.agent":
			var msg struct {
				JobID string `json:"job_id"`
				ID    string `json:"id"`
				Seq   int    `json:"seq"`
				Text  string `json:"text"`
				Done  bool   `json:"done"`
			}
			if json.Unmarshal(data, &msg) == nil {
				h.Pool.ChatAgent(msg.JobID, msg.ID, msg.Seq, msg.Text, msg.Done)
			}
		case "job.done":
			var msg struct {
				JobID string `json:"job_id"`
				OK    bool   `json:"ok"`
			}
			if json.Unmarshal(data, &msg) == nil {
				h.Pool.Done(msg.JobID, msg.OK)
			}
		}
	}
}
