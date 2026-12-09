// Package ws is the page WebSocket endpoint.
package ws

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"regexp"
	"strings"
	"sync/atomic"
	"time"

	"github.com/coder/websocket"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/clientip"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/config"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/hosted"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/httpx"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/jsonx"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/limits"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/log"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/sessions"
)

const subprotocol = "bridge.v1"

var appRe = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,63}$`)

// Handler serves GET /page.
type Handler struct {
	Cfg   *config.Config
	Log   *log.Logger
	Store *sessions.Store
	Pool  *hosted.Pool
}

type outFrame struct {
	data      []byte
	closeCode int
	closeWhy  string
}

type pipe struct {
	conn *websocket.Conn
	out  chan outFrame
}

func (p *pipe) Send(msg any) (err error) {
	defer func() {
		if recover() != nil {
			err = errors.New("closed")
		}
	}()
	b, err := jsonx.Encode(msg)
	if err != nil {
		return err
	}
	select {
	case p.out <- outFrame{data: b}:
		return nil
	default:
		return errors.New("slow consumer")
	}
}

func (p *pipe) Close(code int, reason string) (err error) {
	defer func() {
		if recover() != nil {
			err = p.conn.Close(websocket.StatusCode(code), reason)
		}
	}()
	timer := time.NewTimer(time.Second)
	defer timer.Stop()
	select {
	case p.out <- outFrame{closeCode: code, closeWhy: reason}:
		return nil
	case <-timer.C:
		return p.conn.Close(websocket.StatusCode(code), reason)
	}
}

func (p *pipe) writeLoop() {
	for fr := range p.out {
		if fr.closeCode != 0 {
			_ = p.conn.Close(websocket.StatusCode(fr.closeCode), fr.closeWhy)
			return
		}
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		err := p.conn.Write(ctx, websocket.MessageText, fr.data)
		cancel()
		if err != nil {
			return
		}
	}
}

// ServeHTTP upgrades a page connection.
func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		w.Header().Set("Allow", "GET")
		httpx.Write(w, http.StatusMethodNotAllowed, map[string]string{"error": "method_not_allowed"})
		return
	}
	if !offered(r, subprotocol) {
		h.refused(r, "protocol")
		httpx.Write(w, http.StatusUpgradeRequired, map[string]any{
			"error": "unsupported_protocol", "supported": []string{subprotocol},
		})
		return
	}
	origin := r.Header.Get("Origin")
	if !h.Cfg.OriginAllowed(origin) {
		h.refused(r, "origin")
		httpx.Write(w, http.StatusForbidden, map[string]string{"error": "origin_not_allowed"})
		return
	}
	ip := clientip.FromRequest(r, h.Cfg.TrustProxyHeader, h.Cfg.TrustedProxies)
	ipStr := ""
	if ip != nil {
		ipStr = ip.String()
	}
	total, forIP, resumable := h.Store.Counts(ipStr)
	if (total >= h.Cfg.MaxSessions || forIP >= h.Cfg.MaxSessionsPerIP) && !resumable {
		h.refused(r, "limit")
		httpx.Write(w, http.StatusTooManyRequests, map[string]string{"error": "too_many_sessions"})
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
	h.Log.Info("page.connected", map[string]any{"origin": origin, "ip_prefix": clientip.Prefix(ip)})
	h.serve(conn, origin, ipStr)
}

func (h *Handler) serve(conn *websocket.Conn, origin, ip string) {
	p := &pipe{conn: conn, out: make(chan outFrame, 32)}
	done := make(chan struct{})
	go func() {
		p.writeLoop()
		close(done)
	}()
	defer func() {
		select {
		case p.out <- outFrame{closeCode: 1000, closeWhy: "bye"}:
		default:
			_ = conn.Close(websocket.StatusNormalClosure, "bye")
		}
		<-done
		close(p.out)
	}()

	var gotHello atomic.Bool
	helloTimer := time.AfterFunc(h.Cfg.HelloTimeout, func() {
		if !gotHello.Load() {
			_ = conn.Close(websocket.StatusPolicyViolation, "hello timeout")
		}
	})
	defer helloTimer.Stop()

	typ, data, err := conn.Read(context.Background())
	gotHello.Store(true)
	helloTimer.Stop()
	if err != nil {
		return
	}
	if typ == websocket.MessageBinary {
		_ = conn.Close(websocket.StatusUnsupportedData, "binary")
		return
	}
	obj, err := jsonx.ParseObject(data, 64)
	if err != nil {
		h.fatal(p, "protocol_error", "invalid json")
		return
	}
	if string(obj["type"]) != `"hello"` {
		h.fatal(p, "bad_hello", "first message must be hello")
		return
	}
	var hello struct {
		Proto  int    `json:"proto"`
		App    string `json:"app"`
		Resume *struct {
			SID        string `json:"sid"`
			PageSecret string `json:"page_secret"`
		} `json:"resume"`
	}
	if err := json.Unmarshal(data, &hello); err != nil || hello.Proto != 1 || !appRe.MatchString(hello.App) {
		h.fatal(p, "bad_hello", "invalid hello")
		return
	}
	var sess *sessions.Session
	var secrets *sessions.Secrets
	resumed := false
	if hello.Resume != nil {
		sess, secrets, err = h.Store.Resume(hello.Resume.SID, hello.Resume.PageSecret, hello.App, origin, ip)
		if err != nil {
			h.fatal(p, "resume_failed", "session cannot be resumed")
			return
		}
		resumed = true
		h.Log.Info("page.resumed", map[string]any{"sid": sess.ID(), "app": hello.App, "origin": origin})
	} else {
		sess, secrets, err = h.Store.Create(hello.App, origin, ip)
		if errors.Is(err, sessions.ErrSessionCap) {
			h.fatal(p, "rate_limited", "too many sessions")
			return
		}
		if err != nil {
			h.fatal(p, "protocol_error", "session failed")
			return
		}
		h.Log.Info("page.hello", map[string]any{"sid": sess.ID(), "app": hello.App, "origin": origin, "ip_prefix": clientip.Prefix(net.ParseIP(ip))})
	}
	sess.Bind(p)
	defer sess.Unbind(p)
	if h.Pool != nil {
		h.Pool.AttachPage(sess.ID(), p)
		defer h.Pool.DetachPage(sess.ID(), p)
	}
	if err := p.Send(welcome(h.Cfg, sess, secrets, resumed)); err != nil {
		return
	}
	h.readLoop(conn, p, sess, clientip.Prefix(net.ParseIP(ip)))
}

func (h *Handler) readLoop(conn *websocket.Conn, p *pipe, sess *sessions.Session, ipPrefix string) {
	stop := make(chan struct{})
	defer close(stop)
	go h.ping(conn, stop)
	bucket := limits.NewBucket(h.Cfg.ControlBurst, h.Cfg.ControlPerSecond)
	for {
		typ, data, err := conn.Read(context.Background())
		if err != nil {
			h.Log.Info("page.disconnected", map[string]any{"sid": sess.ID(), "app": sess.App(), "origin": sess.Origin()})
			return
		}
		if typ == websocket.MessageBinary {
			_ = conn.Close(websocket.StatusUnsupportedData, "binary")
			return
		}
		if !bucket.Allow() {
			h.fatal(p, "rate_limited", "too many control messages")
			return
		}
		obj, err := jsonx.ParseObject(data, 64)
		if err != nil {
			h.fatal(p, "protocol_error", "invalid json")
			return
		}
		msgType := unquote(obj["type"])
		sess.Touch()
		switch msgType {
		case "tools.set":
			h.onTools(p, sess, data)
		case "result":
			h.onResult(sess, data)
		case "approve":
			h.onDecision(p, sess, data, true)
		case "deny":
			h.onDecision(p, sess, data, false)
		case "revoke":
			_ = h.Store.Revoke(sess)
			return
		case "rotate":
			h.onRotate(p, sess)
		case "hosted.request":
			h.onHosted(p, sess, data, ipPrefix)
		case "hosted.cancel":
			if h.Pool != nil {
				h.Pool.Cancel(sess.ID())
			}
		case "chat.user":
			h.onChatUser(sess, data)
		default:
			if _, ok := obj["id"]; ok {
				_ = p.Send(map[string]any{"type": "error", "code": "unknown_type", "message": "unknown message type", "fatal": false})
			}
		}
	}
}

func (h *Handler) ping(conn *websocket.Conn, stop <-chan struct{}) {
	interval := h.Cfg.PingInterval
	if interval <= 0 {
		return
	}
	t := time.NewTicker(interval)
	defer t.Stop()
	for {
		select {
		case <-stop:
			return
		case <-t.C:
			timer := time.AfterFunc(h.Cfg.PingTimeout, func() {
				_ = conn.Close(websocket.StatusGoingAway, "ping timeout")
			})
			err := conn.Ping(context.Background())
			if !timer.Stop() || err != nil {
				return
			}
		}
	}
}

func (h *Handler) onTools(p *pipe, sess *sessions.Session, data []byte) {
	var msg struct {
		Tools []json.RawMessage `json:"tools"`
	}
	if err := json.Unmarshal(data, &msg); err != nil || msg.Tools == nil {
		_ = p.Send(map[string]any{"type": "error", "code": "bad_tools", "message": "invalid tools.set", "fatal": false})
		return
	}
	n, hash, err := sess.SetTools(msg.Tools)
	if err != nil {
		_ = p.Send(map[string]any{"type": "error", "code": "bad_tools", "message": err.Error(), "fatal": false})
		return
	}
	_ = p.Send(map[string]any{"type": "tools.ok", "count": n, "hash": hash})
	h.Log.Info("tools.set", map[string]any{"sid": sess.ID(), "app": sess.App(), "origin": sess.Origin(), "status": n})
}

func (h *Handler) onResult(sess *sessions.Session, data []byte) {
	var msg struct {
		ID     string          `json:"id"`
		Result json.RawMessage `json:"result"`
	}
	if err := json.Unmarshal(data, &msg); err != nil || msg.ID == "" {
		return
	}
	sess.DeliverResult(msg.ID, msg.Result)
}

func (h *Handler) onDecision(p *pipe, sess *sessions.Session, data []byte, approve bool) {
	var msg struct {
		RequestID string `json:"request_id"`
	}
	if err := json.Unmarshal(data, &msg); err != nil || msg.RequestID == "" {
		_ = p.Send(map[string]any{"type": "error", "code": "invalid_state", "message": "missing request_id", "fatal": false})
		return
	}
	if approve {
		displaced, err := sess.Approve(msg.RequestID)
		if err != nil {
			_ = p.Send(map[string]any{"type": "error", "code": "invalid_state", "message": "no matching approval request", "fatal": false})
			return
		}
		if displaced {
			_ = p.Send(map[string]any{"type": "agent.status", "event": "displaced"})
		}
		_ = p.Send(map[string]any{"type": "agent.status", "event": "approved"})
		return
	}
	if err := sess.Deny(msg.RequestID); err != nil {
		_ = p.Send(map[string]any{"type": "error", "code": "invalid_state", "message": "no matching approval request", "fatal": false})
		return
	}
	_ = p.Send(map[string]any{"type": "agent.status", "event": "denied"})
}

func (h *Handler) onHosted(p *pipe, sess *sessions.Session, data []byte, ipPrefix string) {
	if h.Pool == nil {
		_ = p.Send(map[string]any{"type": "hosted.error", "code": "hosted_disabled", "message": "hosted pool is off"})
		return
	}
	var msg struct {
		Invite string `json:"invite"`
		Secret string `json:"redemption_secret"`
	}
	if err := json.Unmarshal(data, &msg); err != nil || msg.Invite == "" {
		_ = p.Send(map[string]any{"type": "hosted.error", "code": "bad_invite", "message": "missing invite"})
		return
	}
	h.Pool.Request(sess, msg.Invite, msg.Secret, ipPrefix)
}

func (h *Handler) onChatUser(sess *sessions.Session, data []byte) {
	if h.Pool == nil {
		return
	}
	var msg struct {
		ID   string `json:"id"`
		Text string `json:"text"`
	}
	if json.Unmarshal(data, &msg) != nil {
		return
	}
	h.Pool.ChatUser(sess.ID(), msg.ID, msg.Text)
}

func (h *Handler) onRotate(p *pipe, sess *sessions.Session) {
	token, err := h.Store.Rotate(sess)
	if err != nil {
		_ = p.Send(map[string]any{"type": "error", "code": "invalid_state", "message": "cannot rotate", "fatal": false})
		return
	}
	_ = p.Send(map[string]any{
		"type":        "rotated",
		"agent_token": token,
		"agent_url":   agentURL(h.Cfg, token),
	})
}

func (h *Handler) fatal(p *pipe, code, message string) {
	_ = p.Send(map[string]any{"type": "error", "code": code, "message": message, "fatal": true})
	_ = p.Close(1008, code)
}

func (h *Handler) refused(r *http.Request, reason string) {
	ip := clientip.FromRequest(r, h.Cfg.TrustProxyHeader, h.Cfg.TrustedProxies)
	h.Log.Info("page.refused", map[string]any{
		"origin": r.Header.Get("Origin"), "reason": reason, "ip_prefix": clientip.Prefix(ip),
	})
}

func welcome(cfg *config.Config, sess *sessions.Session, secrets *sessions.Secrets, resumed bool) map[string]any {
	return map[string]any{
		"type":           "welcome",
		"sid":            secrets.SID,
		"resumed":        resumed,
		"page_secret":    secrets.PageSecret,
		"agent_token":    secrets.AgentToken,
		"agent_url":      agentURL(cfg, secrets.AgentToken),
		"mcp_header_url": strings.TrimRight(cfg.PublicURL, "/") + "/mcp",
		"state":          string(sess.State()),
		"created_at":     sess.CreatedAt().UTC().Format(time.RFC3339),
		"expires_at":     sess.ExpiresAt().UTC().Format(time.RFC3339),
		"idle_timeout_s": int(cfg.IdleTimeout.Seconds()),
		"limits": map[string]any{
			"max_frame_bytes": cfg.MaxFrameBytes,
			"max_tools":       cfg.MaxTools,
			"call_timeout_s":  int(cfg.CallTimeout.Seconds()),
		},
	}
}

func agentURL(cfg *config.Config, token string) string {
	base := strings.TrimRight(cfg.PublicURL, "/") + "/mcp"
	if !cfg.AgentURLToken {
		return base
	}
	return base + "/" + token
}

func offered(r *http.Request, want string) bool {
	for _, part := range strings.Split(r.Header.Get("Sec-WebSocket-Protocol"), ",") {
		if strings.TrimSpace(part) == want {
			return true
		}
	}
	return false
}

func unquote(raw json.RawMessage) string {
	var s string
	if err := json.Unmarshal(raw, &s); err != nil {
		return ""
	}
	return s
}
