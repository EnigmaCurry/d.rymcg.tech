package sessions

import (
	"bytes"
	"context"
	"encoding/json"
	"sync"
	"time"
)

// State is the session lifecycle state sent to the page.
type State string

const (
	StateRegistered State = "registered"
	StatePending    State = "pending_agent"
	StateApproved   State = "approved"
	StateRevoked    State = "revoked"
	StateExpired    State = "expired"
)

// GateResult is the outcome of an agent fingerprint check.
type GateResult int

const (
	GateOK GateResult = iota
	GateDenied
	GateAwaiting
	GateTimeout
	GatePageDown
	GateEnded
	GateCancelled
)

// Message is the user-facing text for a non-OK gate result.
func (g GateResult) Message() string {
	switch g {
	case GateDenied:
		return MsgDenied
	case GateAwaiting:
		return MsgAwaiting
	case GateTimeout:
		return MsgApprovalTimeout
	case GatePageDown:
		return MsgPageDown
	case GateEnded:
		return MsgEnded
	case GateCancelled:
		return MsgCancelled
	default:
		return ""
	}
}

// Session is one page's relay state.
type Session struct {
	store              *Store
	mu                 sync.Mutex
	sid                string
	app                string
	origin             string
	pageIP             string
	pageSecret         string
	pageSecretHash     [32]byte
	agentToken         string
	agentTokenHash     [32]byte
	state              State
	tools              []Tool
	toolsHash          string
	sender             Sender
	approved           *Agent
	pending            *Approval
	denied             []Agent
	calls              map[string]chan TextResult
	cancels            map[string]func()
	pageUp             bool
	pageDisconnectedAt time.Time
	createdAt          time.Time
	lastActivity       time.Time
	expiresAt          time.Time
	tombstoneAt        time.Time
	agentSeen          bool
	nextCall           int64
	nextApproval       int64
	pageWaiters        []chan struct{}
}

// Approval is one in-flight first-contact request.
type Approval struct {
	ID        string
	Agent     Agent
	ExpiresAt time.Time
	mu        sync.Mutex
	decision  string
	done      chan struct{}
}

func newApproval(id string, agent Agent, expires time.Time) *Approval {
	return &Approval{ID: id, Agent: agent, ExpiresAt: expires, done: make(chan struct{})}
}

// Decided reports whether the page or the sweeper already settled this request.
func (a *Approval) Decided() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.decision != ""
}

// Finish settles the approval once.
func (a *Approval) Finish(decision string) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.decision != "" {
		return false
	}
	a.decision = decision
	close(a.done)
	return true
}

// Wait blocks until the approval is settled or ctx ends.
func (a *Approval) Wait(ctx context.Context) (string, bool) {
	select {
	case <-a.done:
		a.mu.Lock()
		d := a.decision
		a.mu.Unlock()
		return d, true
	case <-ctx.Done():
		return "", false
	}
}

// Message is the agent.request frame.
func (a *Approval) Message() map[string]any {
	agent := map[string]any{
		"ip_prefix":   a.Agent.IPPrefix,
		"user_agent":  a.Agent.UserAgent,
		"client_name": a.Agent.ClientName,
	}
	if a.Agent.ClientVersion != "" {
		agent["client_version"] = a.Agent.ClientVersion
	}
	return map[string]any{
		"type":       "agent.request",
		"request_id": a.ID,
		"agent":      agent,
		"expires_at": a.ExpiresAt.UTC().Format(time.RFC3339),
	}
}

func (s *Session) terminal() bool {
	return s.state == StateRevoked || s.state == StateExpired
}

// ID is the public session id.
func (s *Session) ID() string { return s.sid }

// App is the page's app id.
func (s *Session) App() string { return s.app }

// Origin is the page origin captured at creation.
func (s *Session) Origin() string { return s.origin }

// State returns the current lifecycle state.
func (s *Session) State() State {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.state
}

// PageUp reports whether a page socket is attached.
func (s *Session) PageUp() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.pageUp
}

// ExpiresAt is the absolute session deadline.
func (s *Session) ExpiresAt() time.Time {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.expiresAt
}

// CreatedAt is when the session was minted.
func (s *Session) CreatedAt() time.Time {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.createdAt
}

// Touch records activity from either side.
func (s *Session) Touch() {
	s.mu.Lock()
	s.lastActivity = s.store.Now()
	s.mu.Unlock()
}

// MarkAgent records that some agent has contacted the session.
func (s *Session) MarkAgent() {
	s.mu.Lock()
	s.agentSeen = true
	s.lastActivity = s.store.Now()
	s.mu.Unlock()
}

// Bind attaches a page socket, replacing any older one.
func (s *Session) Bind(sender Sender) {
	s.mu.Lock()
	old := s.sender
	s.sender = sender
	s.pageUp = true
	s.pageDisconnectedAt = time.Time{}
	waiters := s.pageWaiters
	s.pageWaiters = nil
	var pending any
	if s.pending != nil && !s.pending.Decided() {
		pending = s.pending.Message()
	}
	s.mu.Unlock()
	for _, ch := range waiters {
		close(ch)
	}
	if old != nil && old != sender {
		_ = old.Send(map[string]any{"type": "closed", "reason": "replaced"})
		_ = old.Close(4003, "replaced")
	}
	if pending != nil {
		_ = sender.Send(pending)
	}
}

// Unbind detaches sender if it is still current.
func (s *Session) Unbind(sender Sender) {
	s.mu.Lock()
	if s.sender != sender {
		s.mu.Unlock()
		return
	}
	s.sender = nil
	s.pageUp = false
	terminal := s.terminal()
	if !terminal {
		s.pageDisconnectedAt = s.store.Now()
	}
	var calls map[string]chan TextResult
	if !terminal {
		calls = s.takeCallsLocked()
	}
	s.mu.Unlock()
	failCalls(calls, MsgPageDown)
}

// SetTools replaces the tool list, or leaves it unchanged when raw is invalid.
func (s *Session) SetTools(raws []json.RawMessage) (int, string, error) {
	tools, err := ValidateTools(raws, s.store.cfg.MaxTools, s.store.cfg.MaxSchemaBytes, 16)
	if err != nil {
		return 0, "", err
	}
	sum := hashTools(tools)
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.terminal() {
		return 0, "", ErrInvalidState
	}
	s.tools = tools
	s.toolsHash = sum
	s.lastActivity = s.store.Now()
	return len(tools), sum, nil
}

// Tools returns a copy of the registered tools.
func (s *Session) Tools() []Tool {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]Tool, len(s.tools))
	copy(out, s.tools)
	return out
}

// Approve settles the pending request in favor of the agent.
func (s *Session) Approve(requestID string) (displaced bool, err error) {
	s.mu.Lock()
	if s.terminal() || s.pending == nil || s.pending.ID != requestID || s.pending.Decided() {
		s.mu.Unlock()
		return false, ErrInvalidState
	}
	pend := s.pending
	s.pending = nil
	if s.approved != nil && !sameAgent(*s.approved, pend.Agent) {
		s.denied = append(s.denied, *s.approved)
		displaced = true
	}
	ag := pend.Agent
	s.approved = &ag
	s.state = StateApproved
	s.lastActivity = s.store.Now()
	fields := s.fieldsLocked()
	fields["agent_fp8"] = ag.FP8()
	s.mu.Unlock()
	pend.Finish("approved")
	s.store.info("agent.approved", fields)
	return displaced, nil
}

// Deny rejects the pending fingerprint until rotate.
func (s *Session) Deny(requestID string) error {
	s.mu.Lock()
	if s.terminal() || s.pending == nil || s.pending.ID != requestID || s.pending.Decided() {
		s.mu.Unlock()
		return ErrInvalidState
	}
	pend := s.pending
	s.pending = nil
	s.denied = append(s.denied, pend.Agent)
	if s.approved == nil {
		s.state = StateRegistered
	} else {
		s.state = StateApproved
	}
	s.lastActivity = s.store.Now()
	fields := s.fieldsLocked()
	fields["agent_fp8"] = pend.Agent.FP8()
	fields["reason"] = "denied"
	s.mu.Unlock()
	pend.Finish("denied")
	s.store.info("agent.denied", fields)
	return nil
}

// ExpireApproval times a pending request out without adding it to the denied set.
func (s *Session) ExpireApproval(now time.Time) bool {
	s.mu.Lock()
	if s.pending == nil || s.pending.Decided() || now.Before(s.pending.ExpiresAt) {
		s.mu.Unlock()
		return false
	}
	pend := s.pending
	s.pending = nil
	if s.approved == nil {
		s.state = StateRegistered
	} else {
		s.state = StateApproved
	}
	fields := s.fieldsLocked()
	fields["agent_fp8"] = pend.Agent.FP8()
	fields["reason"] = "approval_timeout"
	sender := s.sender
	s.mu.Unlock()
	pend.Finish("timeout")
	if sender != nil {
		_ = sender.Send(map[string]any{"type": "agent.status", "event": "approval_timeout"})
	}
	s.store.info("agent.denied", fields)
	return true
}

// Gate applies the first-contact policy. It may block up to the approval hold.
func (s *Session) Gate(ctx context.Context, agent Agent) GateResult {
	if !s.store.cfg.RequireApproval {
		s.mu.Lock()
		if !s.terminal() {
			ag := agent
			s.approved = &ag
			if s.state == StateRegistered || s.state == StatePending {
				s.state = StateApproved
			}
			s.agentSeen = true
			s.lastActivity = s.store.Now()
		} else {
			s.mu.Unlock()
			return GateEnded
		}
		s.mu.Unlock()
		return GateOK
	}

	s.mu.Lock()
	if s.terminal() {
		s.mu.Unlock()
		return GateEnded
	}
	s.agentSeen = true
	s.lastActivity = s.store.Now()
	if s.approved != nil && sameAgent(*s.approved, agent) {
		s.mu.Unlock()
		return GateOK
	}
	for _, d := range s.denied {
		if sameAgent(d, agent) {
			s.mu.Unlock()
			return GateDenied
		}
	}
	if s.pending != nil && !s.pending.Decided() {
		if sameAgent(s.pending.Agent, agent) {
			pend := s.pending
			sender := s.sender
			s.mu.Unlock()
			if sender != nil {
				_ = sender.Send(map[string]any{
					"type":  "agent.status",
					"event": "request_seen",
					"agent": agentMap(agent),
				})
			}
			return s.waitApproval(ctx, pend)
		}
		s.mu.Unlock()
		return GateAwaiting
	}
	if !s.pageUp {
		s.mu.Unlock()
		if s.store.cfg.PageWait > 0 {
			wctx, cancel := context.WithTimeout(ctx, s.store.cfg.PageWait)
			ok := s.WaitPage(wctx)
			cancel()
			if ctx.Err() != nil {
				return GateCancelled
			}
			if !ok {
				return GatePageDown
			}
		} else {
			return GatePageDown
		}
		return s.Gate(ctx, agent)
	}
	s.nextApproval++
	pend := newApproval(fmtID("ar-", s.nextApproval), agent, s.store.Now().Add(s.store.cfg.ApprovalTimeout))
	s.pending = pend
	if s.approved == nil {
		s.state = StatePending
	}
	sender := s.sender
	fields := s.fieldsLocked()
	fields["agent_fp8"] = agent.FP8()
	fields["ip_prefix"] = agent.IPPrefix
	s.mu.Unlock()
	if sender != nil {
		_ = sender.Send(pend.Message())
	}
	s.store.info("agent.request", fields)
	return s.waitApproval(ctx, pend)
}

func (s *Session) waitApproval(ctx context.Context, pend *Approval) GateResult {
	hold := s.store.cfg.ApprovalHold
	hctx, cancel := context.WithTimeout(ctx, hold)
	defer cancel()
	decision, ok := pend.Wait(hctx)
	if !ok {
		if ctx.Err() != nil {
			return GateCancelled
		}
		return GateAwaiting
	}
	switch decision {
	case "approved":
		return GateOK
	case "denied":
		return GateDenied
	case "timeout":
		return GateTimeout
	default:
		return GateEnded
	}
}

// WaitPage blocks until a page socket is attached or ctx ends.
func (s *Session) WaitPage(ctx context.Context) bool {
	s.mu.Lock()
	if s.pageUp {
		s.mu.Unlock()
		return true
	}
	if s.terminal() || len(s.pageWaiters) >= 32 {
		s.mu.Unlock()
		return false
	}
	ch := make(chan struct{})
	s.pageWaiters = append(s.pageWaiters, ch)
	s.mu.Unlock()
	select {
	case <-ch:
		return true
	case <-ctx.Done():
		return s.PageUp()
	}
}

type skipApprovalKey struct{}

// WithSkipApproval marks a context as a hosted-pool agent. Those calls skip the Allow prompt.
func WithSkipApproval(ctx context.Context) context.Context {
	return context.WithValue(ctx, skipApprovalKey{}, true)
}

// SkipApproval reports whether the context belongs to a hosted-pool agent.
func SkipApproval(ctx context.Context) bool {
	v, _ := ctx.Value(skipApprovalKey{}).(bool)
	return v
}

// CallTool validates, gates, and forwards one tools/call.
func (s *Session) CallTool(ctx context.Context, name string, args json.RawMessage, agent Agent) (TextResult, error) {
	if len(bytes.TrimSpace(args)) == 0 {
		args = []byte(`{}`)
	}
	if !bytes.HasPrefix(bytes.TrimSpace(args), []byte("{")) {
		return TextResult{}, &ProtocolError{Code: -32602, Message: "arguments must be an object"}
	}
	if len(args) > s.store.cfg.MaxArgsBytes {
		return TextResult{}, &ProtocolError{Code: -32602, Message: "arguments too large"}
	}
	s.mu.Lock()
	if s.terminal() {
		s.mu.Unlock()
		return ToolError(MsgEnded), nil
	}
	var found bool
	for _, tool := range s.tools {
		if tool.Name == name {
			found = true
			break
		}
	}
	s.mu.Unlock()
	if name == "" || !found {
		return TextResult{}, &ProtocolError{Code: -32602, Message: "Unknown tool"}
	}
	if SkipApproval(ctx) {
		return s.forward(ctx, name, args)
	}
	switch g := s.Gate(ctx, agent); g {
	case GateOK:
	default:
		return ToolError(g.Message()), nil
	}
	return s.forward(ctx, name, args)
}

func (s *Session) forward(ctx context.Context, name string, args json.RawMessage) (TextResult, error) {
	if !s.PageUp() {
		if s.store.cfg.PageWait > 0 {
			wctx, cancel := context.WithTimeout(ctx, s.store.cfg.PageWait)
			ok := s.WaitPage(wctx)
			cancel()
			if !ok {
				if ctx.Err() != nil {
					return ToolError(MsgCancelled), nil
				}
				return ToolError(MsgPageDown), nil
			}
		} else {
			return ToolError(MsgPageDown), nil
		}
	}
	s.mu.Lock()
	if s.terminal() {
		s.mu.Unlock()
		return ToolError(MsgEnded), nil
	}
	if !s.pageUp || s.sender == nil {
		s.mu.Unlock()
		return ToolError(MsgPageDown), nil
	}
	if len(s.calls) >= s.store.cfg.MaxInflightCalls {
		s.mu.Unlock()
		return ToolError(MsgTooMany), nil
	}
	s.nextCall++
	id := fmtID("c-", s.nextCall)
	ch := make(chan TextResult, 1)
	s.calls[id] = ch
	sender := s.sender
	timeout := s.store.cfg.CallTimeout
	s.mu.Unlock()
	msg := map[string]any{
		"type":       "call",
		"id":         id,
		"name":       name,
		"arguments":  json.RawMessage(args),
		"timeout_ms": int(timeout / time.Millisecond),
	}
	if err := sender.Send(msg); err != nil {
		s.dropCall(id)
		return ToolError(MsgPageDown), nil
	}
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case res := <-ch:
		return res, nil
	case <-timer.C:
		s.dropCall(id)
		return ToolError(MsgCallTimeout), nil
	case <-ctx.Done():
		s.dropCall(id)
		return ToolError(MsgCancelled), nil
	}
}

// DeliverResult completes a forwarded call.
func (s *Session) DeliverResult(id string, raw json.RawMessage) {
	res, ok := parsePageResult(raw, s.store.cfg.MaxResultBytes)
	if !ok {
		res = ToolError(MsgBadResult)
	}
	s.mu.Lock()
	ch := s.calls[id]
	delete(s.calls, id)
	s.lastActivity = s.store.Now()
	s.mu.Unlock()
	if ch == nil {
		return
	}
	select {
	case ch <- res:
	default:
	}
}

// RegisterCancel records a cancel func for a JSON-RPC id.
func (s *Session) RegisterCancel(id string, cancel func()) {
	s.mu.Lock()
	s.cancels[id] = cancel
	s.mu.Unlock()
}

// UnregisterCancel removes a cancel func.
func (s *Session) UnregisterCancel(id string) {
	s.mu.Lock()
	delete(s.cancels, id)
	s.mu.Unlock()
}

// CancelRPC aborts a forwarded call by JSON-RPC id.
func (s *Session) CancelRPC(id string) bool {
	s.mu.Lock()
	cancel := s.cancels[id]
	s.mu.Unlock()
	if cancel == nil {
		return false
	}
	cancel()
	return true
}

func (s *Session) dropCall(id string) {
	s.mu.Lock()
	delete(s.calls, id)
	s.mu.Unlock()
}

func (s *Session) takeCallsLocked() map[string]chan TextResult {
	calls := s.calls
	s.calls = map[string]chan TextResult{}
	return calls
}

func (s *Session) fieldsLocked() map[string]any {
	return map[string]any{"sid": s.sid, "app": s.app, "origin": s.origin}
}

func fmtID(prefix string, n int64) string {
	return prefix + itoa(n)
}

func itoa(n int64) string {
	if n == 0 {
		return "0"
	}
	var buf [20]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	return string(buf[i:])
}

func agentMap(a Agent) map[string]any {
	m := map[string]any{
		"ip_prefix":   a.IPPrefix,
		"user_agent":  a.UserAgent,
		"client_name": a.ClientName,
	}
	if a.ClientVersion != "" {
		m["client_version"] = a.ClientVersion
	}
	return m
}
