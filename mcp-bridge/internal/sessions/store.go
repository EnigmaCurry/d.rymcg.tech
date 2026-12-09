package sessions

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"sync"
	"sync/atomic"
	"time"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/config"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/log"
)

var (
	// ErrResume means the page hello could not resume a session.
	ErrResume = errors.New("resume_failed")
	// ErrSessionCap means a new session would exceed a cap.
	ErrSessionCap = errors.New("too_many_sessions")
	// ErrInvalidState means the page message does not match the session state.
	ErrInvalidState = errors.New("invalid_state")
)

// Secrets are the plaintext values sent to the owning page.
type Secrets struct {
	SID        string
	PageSecret string
	AgentToken string
}

// Sender is the page socket attached to a session.
type Sender interface {
	Send(msg any) error
	Close(code int, reason string) error
}

// Store is the in-memory session table.
type Store struct {
	cfg     *config.Config
	log     *log.Logger
	mu      sync.Mutex
	bySID   map[string]*Session
	byToken map[[32]byte]string
	hosted  map[[32]byte]string
	dummy   [32]byte
	clock   atomic.Value
}

// NewStore returns an empty store.
func NewStore(cfg *config.Config, logger *log.Logger) *Store {
	var dummy [32]byte
	_, _ = rand.Read(dummy[:])
	return &Store{
		cfg:     cfg,
		log:     logger,
		bySID:   map[string]*Session{},
		byToken: map[[32]byte]string{},
		hosted:  map[[32]byte]string{},
		dummy:   dummy,
	}
}

// SetClock overrides the clock. fn must not call back into the store.
func (s *Store) SetClock(fn func() time.Time) { s.clock.Store(fn) }

// Now returns the current time.
func (s *Store) Now() time.Time {
	if v := s.clock.Load(); v != nil {
		return v.(func() time.Time)()
	}
	return time.Now()
}

// Config returns the store configuration.
func (s *Store) Config() *config.Config { return s.cfg }

// Create mints a session. ip is the page's client IP.
func (s *Store) Create(app, origin, ip string) (*Session, *Secrets, error) {
	sid, err := mint(16)
	if err != nil {
		return nil, nil, err
	}
	page, pageHash, err := mintHash(32)
	if err != nil {
		return nil, nil, err
	}
	token, tokenHash, err := mintHash(32)
	if err != nil {
		return nil, nil, err
	}
	now := s.Now()
	s.mu.Lock()
	defer s.mu.Unlock()
	total, forIP := s.countsLocked(ip)
	if total >= s.cfg.MaxSessions || forIP >= s.cfg.MaxSessionsPerIP {
		return nil, nil, ErrSessionCap
	}
	for s.bySID[sid] != nil {
		sid, err = mint(16)
		if err != nil {
			return nil, nil, err
		}
	}
	sess := &Session{
		store:          s,
		sid:            sid,
		app:            app,
		origin:         origin,
		pageIP:         ip,
		pageSecret:     page,
		pageSecretHash: pageHash,
		agentToken:     token,
		agentTokenHash: tokenHash,
		state:          StateRegistered,
		calls:          map[string]chan TextResult{},
		cancels:        map[string]func(){},
		createdAt:      now,
		lastActivity:   now,
		expiresAt:      now.Add(s.cfg.SessionTTL),
	}
	s.bySID[sid] = sess
	s.byToken[tokenHash] = sid
	return sess, &Secrets{SID: sid, PageSecret: page, AgentToken: token}, nil
}

// Resume checks sid, page secret, app, and origin.
func (s *Store) Resume(sid, pageSecret, app, origin, ip string) (*Session, *Secrets, error) {
	sum := sha256.Sum256([]byte(pageSecret))
	s.mu.Lock()
	sess := s.bySID[sid]
	if sess == nil {
		subtle.ConstantTimeCompare(sum[:], s.dummy[:])
		s.mu.Unlock()
		return nil, nil, ErrResume
	}
	sess.mu.Lock()
	match := subtle.ConstantTimeCompare(sum[:], sess.pageSecretHash[:]) == 1
	okState := match && !sess.terminal() && sess.app == app && sess.origin == origin
	graceFail := okState && !sess.pageUp && !sess.pageDisconnectedAt.IsZero() && s.Now().Sub(sess.pageDisconnectedAt) > s.cfg.PageGrace
	var secrets *Secrets
	if okState && !graceFail {
		sess.pageIP = ip
		sess.lastActivity = s.Now()
		secrets = &Secrets{SID: sess.sid, PageSecret: sess.pageSecret, AgentToken: sess.agentToken}
	}
	sess.mu.Unlock()
	s.mu.Unlock()
	if graceFail {
		s.finish(sess, "grace")
		return nil, nil, ErrResume
	}
	if secrets == nil {
		return nil, nil, ErrResume
	}
	return sess, secrets, nil
}

// Lookup finds a session by agent token. Missing and terminal tokens return nil.
// The comparison always runs so a miss is not cheaper than a hit.
func (s *Store) Lookup(token string) *Session {
	sum := sha256.Sum256([]byte(token))
	s.mu.Lock()
	sid, ok := s.byToken[sum]
	var sess *Session
	var cmp [32]byte
	if ok {
		sess = s.bySID[sid]
	}
	if sess != nil {
		sess.mu.Lock()
		cmp = sess.agentTokenHash
		dead := sess.terminal()
		sess.mu.Unlock()
		if dead {
			sess = nil
			cmp = s.dummy
		}
	} else {
		cmp = s.dummy
	}
	good := subtle.ConstantTimeCompare(sum[:], cmp[:]) == 1
	if !good {
		if sid, okh := s.hosted[sum]; okh {
			sess = s.bySID[sid]
			if sess != nil {
				sess.mu.Lock()
				dead := sess.terminal()
				sess.mu.Unlock()
				if !dead && subtle.ConstantTimeCompare(sum[:], sum[:]) == 1 {
					s.mu.Unlock()
					return sess
				}
			}
		}
	}
	s.mu.Unlock()
	if !ok || !good || sess == nil {
		return nil
	}
	return sess
}

// IssueHostedToken mints an agent token that skips page approval.
func (s *Store) IssueHostedToken(sid string) (string, error) {
	token, hash, err := mintHash(32)
	if err != nil {
		return "", err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	sess := s.bySID[sid]
	if sess == nil {
		return "", ErrInvalidState
	}
	for h, id := range s.hosted {
		if id == sid {
			delete(s.hosted, h)
		}
	}
	s.hosted[hash] = sid
	return token, nil
}

// RevokeHostedToken drops the hosted capability for a session.
func (s *Store) RevokeHostedToken(sid string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for h, id := range s.hosted {
		if id == sid {
			delete(s.hosted, h)
		}
	}
}

// HostedToken reports whether token is a hosted-pool capability.
func (s *Store) HostedToken(token string) bool {
	sum := sha256.Sum256([]byte(token))
	s.mu.Lock()
	defer s.mu.Unlock()
	_, ok := s.hosted[sum]
	return ok
}

// Counts reports live sessions and whether ip has one waiting to resume.
func (s *Store) Counts(ip string) (total, forIP int, resumable bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.Now()
	for _, sess := range s.bySID {
		sess.mu.Lock()
		if !sess.terminal() {
			total++
			if sess.pageIP == ip {
				forIP++
				if !sess.pageUp && !sess.pageDisconnectedAt.IsZero() && now.Sub(sess.pageDisconnectedAt) <= s.cfg.PageGrace {
					resumable = true
				}
			}
		}
		sess.mu.Unlock()
	}
	return total, forIP, resumable
}

func (s *Store) countsLocked(ip string) (total, forIP int) {
	for _, sess := range s.bySID {
		sess.mu.Lock()
		if !sess.terminal() {
			total++
			if sess.pageIP == ip {
				forIP++
			}
		}
		sess.mu.Unlock()
	}
	return total, forIP
}

// Sweep expires due sessions, drops tombstones, and times out approvals.
func (s *Store) Sweep() {
	now := s.Now()
	type item struct {
		sess   *Session
		reason string
	}
	s.mu.Lock()
	var due []item
	for id, sess := range s.bySID {
		sess.mu.Lock()
		if sess.terminal() {
			if !sess.tombstoneAt.IsZero() && !now.Before(sess.tombstoneAt) {
				delete(s.bySID, id)
			}
			sess.mu.Unlock()
			continue
		}
		reason := ""
		switch {
		case !now.Before(sess.expiresAt):
			reason = "expired"
		case now.Sub(sess.lastActivity) >= s.cfg.IdleTimeout:
			reason = "idle"
		case !sess.agentSeen && now.Sub(sess.lastActivity) >= s.cfg.UnpairedIdle:
			reason = "unpaired"
		case !sess.pageUp && !sess.pageDisconnectedAt.IsZero() && now.Sub(sess.pageDisconnectedAt) > s.cfg.PageGrace:
			reason = "grace"
		}
		sess.mu.Unlock()
		if reason != "" {
			due = append(due, item{sess, reason})
		}
	}
	var all []*Session
	for _, sess := range s.bySID {
		all = append(all, sess)
	}
	s.mu.Unlock()
	for _, it := range due {
		s.finish(it.sess, it.reason)
	}
	for _, sess := range all {
		_ = sess.ExpireApproval(now)
	}
}

// Revoke ends the session immediately.
func (s *Store) Revoke(sess *Session) error {
	return s.finish(sess, "revoked")
}

// Rotate mints a new agent token and clears approval.
func (s *Store) Rotate(sess *Session) (string, error) {
	token, hash, err := mintHash(32)
	if err != nil {
		return "", err
	}
	s.mu.Lock()
	sess.mu.Lock()
	if sess.terminal() {
		sess.mu.Unlock()
		s.mu.Unlock()
		return "", ErrInvalidState
	}
	delete(s.byToken, sess.agentTokenHash)
	sess.agentToken = token
	sess.agentTokenHash = hash
	s.byToken[hash] = sess.sid
	sess.approved = nil
	sess.denied = nil
	sess.state = StateRegistered
	pend := sess.pending
	sess.pending = nil
	calls := sess.takeCallsLocked()
	sess.lastActivity = s.Now()
	fields := sess.fieldsLocked()
	sess.mu.Unlock()
	s.mu.Unlock()
	if pend != nil {
		pend.Finish("ended")
	}
	failCalls(calls, MsgEnded)
	s.info("session.rotated", fields)
	return token, nil
}

// Shutdown expires every live session.
func (s *Store) Shutdown() {
	s.mu.Lock()
	var all []*Session
	for _, sess := range s.bySID {
		all = append(all, sess)
	}
	s.mu.Unlock()
	for _, sess := range all {
		s.finish(sess, "shutdown")
	}
}

func (s *Store) finish(sess *Session, reason string) error {
	s.mu.Lock()
	sess.mu.Lock()
	if sess.terminal() {
		sess.mu.Unlock()
		s.mu.Unlock()
		return ErrInvalidState
	}
	wire := reason
	code := 4002
	switch reason {
	case "revoked":
		sess.state = StateRevoked
		code = 4001
	case "shutdown":
		sess.state = StateExpired
		wire = "shutdown"
		code = 1001
	case "idle", "unpaired":
		sess.state = StateExpired
		wire = "idle"
	default:
		sess.state = StateExpired
		wire = "expired"
	}
	sess.tombstoneAt = s.Now().Add(s.cfg.Tombstone)
	delete(s.byToken, sess.agentTokenHash)
	sess.pageSecret = ""
	sess.agentToken = ""
	sender := sess.sender
	sess.sender = nil
	sess.pageUp = false
	pend := sess.pending
	sess.pending = nil
	calls := sess.takeCallsLocked()
	cancels := sess.cancels
	sess.cancels = map[string]func(){}
	fields := sess.fieldsLocked()
	fields["reason"] = reason
	sess.mu.Unlock()
	s.mu.Unlock()
	if pend != nil {
		pend.Finish("ended")
	}
	for _, cancel := range cancels {
		cancel()
	}
	failCalls(calls, MsgEnded)
	if sender != nil {
		_ = sender.Send(map[string]any{"type": "closed", "reason": wire})
		_ = sender.Close(code, wire)
	}
	event := "session.expired"
	if reason == "revoked" {
		event = "session.revoked"
	}
	s.info(event, fields)
	return nil
}

func (s *Store) info(event string, fields map[string]any) {
	if s.log != nil {
		s.log.Info(event, fields)
	}
}

func failCalls(calls map[string]chan TextResult, text string) {
	res := ToolError(text)
	for _, ch := range calls {
		select {
		case ch <- res:
		default:
		}
	}
}

func mint(n int) (string, error) {
	buf := make([]byte, n)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(buf), nil
}

func mintHash(n int) (string, [32]byte, error) {
	tok, err := mint(n)
	if err != nil {
		return "", [32]byte{}, err
	}
	if n == 32 && len(tok) != 43 {
		return "", [32]byte{}, fmt.Errorf("unexpected token length %d", len(tok))
	}
	return tok, sha256.Sum256([]byte(tok)), nil
}
