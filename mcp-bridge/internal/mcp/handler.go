package mcp

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net/http"
	"regexp"
	"strings"
	"time"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/clientip"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/config"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/httpx"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/jsonx"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/limits"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/log"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/sessions"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/version"
)

var tokenRe = regexp.MustCompile(`^[A-Za-z0-9_-]{43}$`)

// Handler is the Streamable HTTP MCP endpoint.
type Handler struct {
	Cfg        *config.Config
	Log        *log.Logger
	Store      *sessions.Store
	IPLimit    *limits.Window
	AuthFail   *limits.Window
	TokenLimit *limits.Window
}

// NewHandler builds the MCP handler and its rate-limit windows.
func NewHandler(cfg *config.Config, logger *log.Logger, store *sessions.Store) *Handler {
	return &Handler{
		Cfg:        cfg,
		Log:        logger,
		Store:      store,
		IPLimit:    limits.NewWindow(cfg.IPReqPerMin, time.Minute),
		AuthFail:   limits.NewWindow(cfg.AuthFailPerMin, time.Minute),
		TokenLimit: limits.NewWindow(cfg.AgentReqPerMin, time.Minute),
	}
}

// ServeHTTP handles /mcp and /mcp/<token>.
func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	httpx.Security(w)
	if h.cors(w, r) && r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	ip := clientip.FromRequest(r, h.Cfg.TrustProxyHeader, h.Cfg.TrustedProxies)
	ipStr := "unknown"
	if ip != nil {
		ipStr = ip.String()
	}
	prefix := clientip.Prefix(ip)
	if r.Method != http.MethodPost {
		if !h.IPLimit.Allow(ipStr) {
			h.rateLimited(w, prefix, nil)
			return
		}
		w.Header().Set("Allow", "POST")
		httpx.Write(w, http.StatusMethodNotAllowed, map[string]string{"error": "method_not_allowed"})
		return
	}
	if !h.IPLimit.Allow(ipStr) {
		h.rateLimited(w, prefix, nil)
		return
	}
	if origin := r.Header.Get("Origin"); origin != "" && !h.Cfg.AgentOriginAllowed(origin) {
		httpx.Write(w, http.StatusForbidden, map[string]string{"error": "origin_not_allowed"})
		return
	}
	if !jsonContent(r.Header.Get("Content-Type")) {
		httpx.Write(w, http.StatusUnsupportedMediaType, map[string]string{"error": "unsupported_media_type"})
		return
	}
	token, badPath, mismatch := h.credentials(r)
	if mismatch {
		httpx.Write(w, http.StatusBadRequest, map[string]string{"error": "bad_request"})
		return
	}
	if badPath || !tokenRe.MatchString(token) {
		h.failAuth(w, ipStr, prefix)
		return
	}
	sess := h.Store.Lookup(token)
	if sess == nil {
		h.failAuth(w, ipStr, prefix)
		return
	}
	if !h.TokenLimit.Allow(sess.ID()) {
		h.Log.Info("agent.rate_limited", map[string]any{"sid": sess.ID(), "ip_prefix": prefix})
		h.writeRPC(w, nil, 429, &rpcError{Code: -32000, Message: "rate limited"})
		return
	}
	sess.MarkAgent()
	body, tooBig := readBody(w, r, h.Cfg.MaxHTTPBodyBytes)
	if tooBig {
		httpx.Write(w, http.StatusRequestEntityTooLarge, map[string]string{"error": "too_large"})
		return
	}
	trim := bytes.TrimSpace(body)
	if len(trim) > 0 && trim[0] == '[' {
		{
			st, rpcErr := errInvalid("Invalid Request")
			h.writeRPC(w, nil, st, rpcErr)
		}
		return
	}
	obj, err := jsonx.ParseObject(body, 64)
	if err != nil {
		if errors.Is(err, jsonx.ErrDuplicateKey) || errors.Is(err, jsonx.ErrDepth) {
			{
				st, rpcErr := errInvalid("Invalid Request")
				h.writeRPC(w, nil, st, rpcErr)
			}
			return
		}
		{
			st, rpcErr := errParse()
			h.writeRPC(w, nil, st, rpcErr)
		}
		return
	}
	if unquote(obj["jsonrpc"]) != "2.0" || unquote(obj["method"]) == "" {
		{
			st, rpcErr := errInvalid("")
			h.writeRPC(w, nil, st, rpcErr)
		}
		return
	}
	method := unquote(obj["method"])
	idRaw, hasID := obj["id"]
	if hasID && (len(bytes.TrimSpace(idRaw)) == 0 || string(bytes.TrimSpace(idRaw)) == "null") {
		{
			st, rpcErr := errInvalid("")
			h.writeRPC(w, nil, st, rpcErr)
		}
		return
	}
	if !hasID {
		h.note(sess, method, obj["params"])
		w.WriteHeader(http.StatusAccepted)
		return
	}
	var pv paramsView
	if raw := obj["params"]; len(raw) > 0 {
		_ = json.Unmarshal(raw, &pv)
	}
	top := parseMeta(obj["_meta"])
	nested := parseMeta(pv.Meta)
	metaVer, metaName, metaVersion := top.ProtocolVersion, top.ClientInfo.Name, top.ClientInfo.Version
	if nested.ProtocolVersion != "" || nested.ClientInfo.Name != "" {
		if metaVer != "" && nested.ProtocolVersion != "" && metaVer != nested.ProtocolVersion {
			{
				st, rpcErr := errMismatch("HeaderMismatch")
				h.writeRPC(w, idRaw, st, rpcErr)
			}
			return
		}
		if nested.ProtocolVersion != "" {
			metaVer = nested.ProtocolVersion
		}
		if nested.ClientInfo.Name != "" {
			metaName = nested.ClientInfo.Name
			metaVersion = nested.ClientInfo.Version
		}
	}
	headerVer := strings.TrimSpace(r.Header.Get("MCP-Protocol-Version"))
	det := detect(h.Cfg.LegacyLenient, method, headerVer, metaVer, metaName, metaVersion, pv.ProtocolVersion, pv.ClientInfo.Name, pv.ClientInfo.Version)
	if det.rpc != nil {
		h.writeRPC(w, idRaw, det.status, det.rpc)
		return
	}
	if st, rpc := checkMethodHeaders(method, pv.Name, r.Header.Get("Mcp-Method"), r.Header.Get("Mcp-Name"), det.modern, h.Cfg.StrictModernHeaders); rpc != nil {
		h.writeRPC(w, idRaw, st, rpc)
		return
	}
	agent := sessions.NewAgent(prefix, r.UserAgent(), det.name, det.version)
	if h.Store.HostedToken(token) {
		r = r.WithContext(sessions.WithSkipApproval(r.Context()))
	}
	h.dispatch(w, r, sess, idRaw, method, pv, det.modern, det.modernInit, agent)
}

func (h *Handler) dispatch(w http.ResponseWriter, r *http.Request, sess *sessions.Session, id json.RawMessage, method string, pv paramsView, modern, modernInit bool, agent sessions.Agent) {
	if method == "subscriptions/listen" || modernInit {
		{
			st, rpcErr := errMethod(true)
			h.writeRPC(w, id, st, rpcErr)
		}
		return
	}
	switch method {
	case "initialize":
		if modern {
			{
				st, rpcErr := errMethod(true)
				h.writeRPC(w, id, st, rpcErr)
			}
			return
		}
		if msg, ok := h.allow(r.Context(), sess, agent); !ok {
			h.writeRPC(w, id, 200, &rpcError{Code: -32603, Message: msg})
			return
		}
		h.writeResult(w, id, 200, map[string]any{
			"protocolVersion": "2025-11-25",
			"capabilities":    map[string]any{"tools": map[string]any{"listChanged": false}},
			"serverInfo":      h.info(),
			"instructions":    instructions,
		})
	case "ping":
		if modern {
			{
				st, rpcErr := errMethod(true)
				h.writeRPC(w, id, st, rpcErr)
			}
			return
		}
		if msg, ok := h.allow(r.Context(), sess, agent); !ok {
			h.writeRPC(w, id, 200, &rpcError{Code: -32603, Message: msg})
			return
		}
		h.writeResult(w, id, 200, map[string]any{})
	case "server/discover":
		if msg, ok := h.allow(r.Context(), sess, agent); !ok {
			h.writeRPC(w, id, 200, &rpcError{Code: -32603, Message: msg})
			return
		}
		h.writeResult(w, id, 200, map[string]any{
			"resultType":        "complete",
			"supportedVersions": []string{"2026-07-28", "2025-11-25"},
			"capabilities":      map[string]any{"tools": map[string]any{}},
			"_meta":             map[string]any{"io.modelcontextprotocol/serverInfo": h.info()},
			"instructions":      instructions,
			"ttlMs":             0,
			"cacheScope":        "private",
		})
	case "tools/list":
		if msg, ok := h.allow(r.Context(), sess, agent); !ok {
			st := 200
			if modern {
				st = 200
			}
			h.writeRPC(w, id, st, &rpcError{Code: -32603, Message: msg})
			return
		}
		tools := sess.Tools()
		if tools == nil {
			tools = []sessions.Tool{}
		}
		result := map[string]any{"tools": tools}
		if modern {
			result["resultType"] = "complete"
			result["ttlMs"] = 0
			result["cacheScope"] = "private"
			result["_meta"] = map[string]any{"io.modelcontextprotocol/serverInfo": h.info()}
		}
		h.writeResult(w, id, 200, result)
	case "tools/call":
		h.call(w, r, sess, id, pv, modern, agent)
	default:
		{
			st, rpcErr := errMethod(modern)
			h.writeRPC(w, id, st, rpcErr)
		}
	}
}

func (h *Handler) allow(ctx context.Context, sess *sessions.Session, agent sessions.Agent) (string, bool) {
	if sessions.SkipApproval(ctx) {
		return "", true
	}
	g := sess.Gate(ctx, agent)
	if g == sessions.GateOK {
		return "", true
	}
	return g.Message(), false
}

func (h *Handler) call(w http.ResponseWriter, r *http.Request, sess *sessions.Session, id json.RawMessage, pv paramsView, modern bool, agent sessions.Agent) {
	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()
	key := string(bytes.TrimSpace(id))
	sess.RegisterCancel(key, cancel)
	defer sess.UnregisterCancel(key)
	fields := map[string]any{
		"sid": sess.ID(), "app": sess.App(), "origin": sess.Origin(),
		"tool": pv.Name, "ip_prefix": agent.IPPrefix, "agent_fp8": agent.FP8(), "method": "tools/call",
	}
	h.Log.Info("call.start", fields)
	start := time.Now()
	res, err := sess.CallTool(ctx, pv.Name, pv.Arguments, agent)
	fields["dur_ms"] = time.Since(start).Milliseconds()
	if err != nil {
		var pe *sessions.ProtocolError
		if errors.As(err, &pe) {
			fields["status"] = "protocol"
			h.Log.Info("call.done", fields)
			{
				st, rpcErr := errParams(pe.Message)
				h.writeRPC(w, id, st, rpcErr)
			}
			return
		}
		fields["status"] = "error"
		h.Log.Error("call.done", fields)
		{
			st, rpcErr := errInternal("")
			h.writeRPC(w, id, st, rpcErr)
		}
		return
	}
	status := "ok"
	event := "call.done"
	if res.IsError {
		status = "error"
		if len(res.Content) > 0 && res.Content[0].Text == sessions.MsgCallTimeout {
			event = "call.timeout"
			status = "timeout"
		}
	}
	fields["status"] = status
	h.Log.Info(event, fields)
	body := map[string]any{"content": res.Content, "isError": res.IsError}
	if modern {
		body["resultType"] = "complete"
		body["_meta"] = map[string]any{"io.modelcontextprotocol/serverInfo": h.info()}
	}
	h.writeResult(w, id, 200, body)
}

func (h *Handler) note(sess *sessions.Session, method string, params json.RawMessage) {
	if method != "notifications/cancelled" {
		return
	}
	var pv paramsView
	_ = json.Unmarshal(params, &pv)
	if len(pv.RequestID) == 0 {
		return
	}
	sess.CancelRPC(string(bytes.TrimSpace(pv.RequestID)))
}

func (h *Handler) info() map[string]string {
	return map[string]string{"name": "mcp-bridge", "version": version.Version}
}

func (h *Handler) credentials(r *http.Request) (token string, badPath, mismatch bool) {
	path := r.URL.Path
	var pathToken string
	switch {
	case path == "/mcp":
	case strings.HasPrefix(path, "/mcp/"):
		rest := strings.TrimPrefix(path, "/mcp/")
		if rest == "" || strings.Contains(rest, "/") || !h.Cfg.AgentURLToken {
			return "", true, false
		}
		pathToken = rest
	default:
		return "", true, false
	}
	headerToken, ok := bearerToken(r.Header.Get("Authorization"))
	if !ok {
		return "", true, false
	}
	if pathToken != "" && headerToken != "" && pathToken != headerToken {
		return "", false, true
	}
	if pathToken != "" {
		return pathToken, false, false
	}
	return headerToken, false, false
}

func (h *Handler) failAuth(w http.ResponseWriter, ip, prefix string) {
	if !h.AuthFail.Allow(ip) {
		h.Log.Info("agent.rate_limited", map[string]any{"ip_prefix": prefix, "reason": "auth"})
		httpx.Write(w, http.StatusTooManyRequests, map[string]string{"error": "rate_limited"})
		return
	}
	h.Log.Info("agent.auth_failed", map[string]any{"ip_prefix": prefix})
	httpx.NotFound(w)
}

func (h *Handler) rateLimited(w http.ResponseWriter, prefix string, id json.RawMessage) {
	h.Log.Info("agent.rate_limited", map[string]any{"ip_prefix": prefix})
	{
		st, rpcErr := errRate()
		h.writeRPC(w, id, st, rpcErr)
	}
}

func (h *Handler) cors(w http.ResponseWriter, r *http.Request) bool {
	origin := r.Header.Get("Origin")
	if origin == "" || !h.Cfg.CORSOrigin(origin) {
		return false
	}
	w.Header().Set("Access-Control-Allow-Origin", origin)
	w.Header().Set("Vary", "Origin")
	w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type, Accept, MCP-Protocol-Version, Mcp-Method, Mcp-Name")
	w.Header().Set("Access-Control-Allow-Methods", "POST, OPTIONS")
	w.Header().Set("Access-Control-Max-Age", "600")
	return true
}

func (h *Handler) writeResult(w http.ResponseWriter, id json.RawMessage, status int, result any) {
	h.writeBody(w, status, id, result, nil)
}

func (h *Handler) writeRPC(w http.ResponseWriter, id json.RawMessage, status int, rpc *rpcError) {
	if rpc == nil {
		return
	}
	h.writeBody(w, status, id, nil, rpc)
}

func (h *Handler) writeBody(w http.ResponseWriter, status int, id json.RawMessage, result any, rpc *rpcError) {
	httpx.Security(w)
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	var buf bytes.Buffer
	buf.WriteString(`{"jsonrpc":"2.0","id":`)
	if len(bytes.TrimSpace(id)) == 0 {
		buf.WriteString("null")
	} else {
		buf.Write(bytes.TrimSpace(id))
	}
	if rpc != nil {
		buf.WriteString(`,"error":`)
		b, _ := jsonx.Encode(rpc)
		buf.Write(b)
	} else {
		buf.WriteString(`,"result":`)
		b, _ := jsonx.Encode(result)
		buf.Write(b)
	}
	buf.WriteByte('}')
	_, _ = w.Write(buf.Bytes())
}

func readBody(w http.ResponseWriter, r *http.Request, max int) ([]byte, bool) {
	r.Body = http.MaxBytesReader(w, r.Body, int64(max))
	body, err := io.ReadAll(r.Body)
	if err == nil {
		return body, false
	}
	var maxErr *http.MaxBytesError
	if errors.As(err, &maxErr) || strings.Contains(err.Error(), "too large") {
		return nil, true
	}
	return nil, true
}

func jsonContent(ct string) bool {
	if strings.TrimSpace(ct) == "" {
		return false
	}
	mt, _, err := mime.ParseMediaType(ct)
	return err == nil && strings.EqualFold(mt, "application/json")
}

func unquote(raw json.RawMessage) string {
	var s string
	if err := json.Unmarshal(raw, &s); err != nil {
		return ""
	}
	return s
}
