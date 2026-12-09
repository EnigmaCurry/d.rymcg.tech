package hosted

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"sync"
	"time"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/config"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/invite"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/log"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/sessions"
)

// Sender delivers a JSON message to a page or worker socket.
type Sender interface {
	Send(msg any) error
}

// Pool is the in-memory job queue plus the SQLite ledger.
type Pool struct {
	cfg   *config.Config
	log   *log.Logger
	store *sessions.Store
	db    *Ledger

	mu       sync.Mutex
	jobs     map[string]*job
	queue    []string
	bySID    map[string]string
	pages    map[string]Sender
	idle     []Sender
	workerOf map[Sender]*job
	running  int
}

type job struct {
	ID       string
	JTI      string
	SID      string
	App      string
	Profile  string
	State    string
	Token    string
	Worker   Sender
	Started  time.Time
	IPPrefix string
}

// NewPool returns a pool. db may be nil only when the pool is disabled; callers pass a real ledger when enabled.
func NewPool(cfg *config.Config, logger *log.Logger, store *sessions.Store, db *Ledger) *Pool {
	return &Pool{
		cfg: cfg, log: logger, store: store, db: db,
		jobs: map[string]*job{}, bySID: map[string]string{}, pages: map[string]Sender{},
		workerOf: map[Sender]*job{},
	}
}

// AttachPage registers the live page socket for a session.
func (p *Pool) AttachPage(sid string, s Sender) {
	if p == nil {
		return
	}
	p.mu.Lock()
	p.pages[sid] = s
	p.mu.Unlock()
}

// DetachPage drops the socket if it is still current.
func (p *Pool) DetachPage(sid string, s Sender) {
	if p == nil {
		return
	}
	p.mu.Lock()
	if p.pages[sid] == s {
		delete(p.pages, sid)
	}
	p.mu.Unlock()
}

// Request redeems an invite and enqueues a job.
func (p *Pool) Request(sess *sessions.Session, rawInvite, secret, ipPrefix string) {
	if p == nil || p.db == nil {
		p.send(sess.ID(), map[string]any{"type": "hosted.error", "code": "hosted_disabled", "message": "hosted pool is off"})
		return
	}
	claims, err := invite.Verify(p.cfg.InvitePubKey, rawInvite, p.store.Now())
	if err != nil {
		code := err.Error()
		if code != "expired" {
			code = "bad_invite"
		}
		p.fail(sess.ID(), claims.JTI, code, "invite rejected")
		return
	}
	if claims.App != sess.App() {
		p.fail(sess.ID(), claims.JTI, "app_mismatch", "invite app does not match this page")
		return
	}
	p.mu.Lock()
	if id, ok := p.bySID[sess.ID()]; ok {
		if j := p.jobs[id]; j != nil && (j.State == "queued" || j.State == "running") {
			p.mu.Unlock()
			p.fail(sess.ID(), claims.JTI, "busy", "a hosted job is already active")
			return
		}
	}
	queued := 0
	for _, id := range p.queue {
		if p.jobs[id] != nil && p.jobs[id].State == "queued" {
			queued++
		}
	}
	full := queued >= p.cfg.HostedMaxQueue
	p.mu.Unlock()
	if full {
		p.fail(sess.ID(), claims.JTI, "pool_full", "hosted queue is full")
		return
	}
	bind, err := p.db.Bind(claims, secret, ipPrefix, p.store.Now())
	if err != nil {
		code := "bad_invite"
		if errors.Is(err, ErrRedeemed) {
			code = "redeemed"
		} else if errors.Is(err, ErrRevoked) {
			code = "revoked"
		} else if err.Error() == "expired" {
			code = "expired"
		}
		p.fail(sess.ID(), claims.JTI, code, err.Error())
		return
	}
	p.mu.Lock()
	queuedNow := 0
	for _, qid := range p.queue {
		if p.jobs[qid] != nil && p.jobs[qid].State == "queued" {
			queuedNow++
		}
	}
	if queuedNow >= p.cfg.HostedMaxQueue {
		p.mu.Unlock()
		if bind.NewSecret != "" {
			_ = p.db.RollbackFirst(claims.JTI)
		}
		p.fail(sess.ID(), claims.JTI, "pool_full", "hosted queue is full")
		return
	}
	id := newID("j-")
	j := &job{ID: id, JTI: claims.JTI, SID: sess.ID(), App: claims.App, Profile: claims.Profile, State: "queued", IPPrefix: ipPrefix}
	p.jobs[id] = j
	p.queue = append(p.queue, id)
	p.bySID[sess.ID()] = id
	pos := p.positionLocked(id)
	p.mu.Unlock()
	_ = p.db.PutJob(id, claims.JTI, sess.ID(), "queued", p.store.Now())
	p.log.Info("hosted.redeemed", map[string]any{"sid": sess.ID(), "app": claims.App, "jti": claims.JTI, "ip_prefix": ipPrefix})
	msg := map[string]any{
		"type": "hosted.accepted", "job_id": id, "state": "queued", "queue_position": pos,
		"ip_shift": bind.IPShift, "budget": budgetMap(bind.Row),
	}
	if bind.NewSecret != "" {
		msg["redemption_secret"] = bind.NewSecret
	}
	p.send(sess.ID(), msg)
	p.dispatch()
}

// Cancel stops the session's active hosted job.
func (p *Pool) Cancel(sid string) {
	if p == nil {
		return
	}
	p.mu.Lock()
	id := p.bySID[sid]
	j := p.jobs[id]
	p.mu.Unlock()
	if j == nil {
		return
	}
	p.finish(j, "cancelled", "cancelled")
}

// ChatUser forwards a visitor message to the worker.
func (p *Pool) ChatUser(sid, id, text string) {
	if p == nil {
		return
	}
	p.mu.Lock()
	j := p.jobs[p.bySID[sid]]
	var w Sender
	if j != nil && j.State == "running" {
		w = j.Worker
	}
	p.mu.Unlock()
	if w == nil {
		p.send(sid, map[string]any{"type": "hosted.error", "code": "no_worker", "message": "no hosted agent is running"})
		return
	}
	_ = w.Send(map[string]any{"type": "chat.user", "job_id": j.ID, "id": id, "text": text})
}

// WorkerHello checks the bearer secret.
func (p *Pool) WorkerHello(secret string) bool {
	if p == nil || len(p.cfg.WorkerAuthHash) != 32 {
		return false
	}
	sum := sha256Sum(secret)
	return subtle.ConstantTimeCompare(sum[:], p.cfg.WorkerAuthHash) == 1
}

// WorkerReady marks a worker as idle and may assign a job.
func (p *Pool) WorkerReady(w Sender) {
	if p == nil {
		return
	}
	p.mu.Lock()
	p.idle = append(p.idle, w)
	p.mu.Unlock()
	p.dispatch()
}

// WorkerGone returns any job the worker held to the queue and kills its token.
func (p *Pool) WorkerGone(w Sender) {
	if p == nil {
		return
	}
	p.mu.Lock()
	j := p.workerOf[w]
	p.idle = dropSender(p.idle, w)
	delete(p.workerOf, w)
	if j != nil && j.Worker == w && j.State == "running" {
		j.Worker = nil
		j.State = "queued"
		p.running--
		if p.running < 0 {
			p.running = 0
		}
		p.store.RevokeHostedToken(j.SID)
		j.Token = ""
		p.queue = append([]string{j.ID}, p.queue...)
	}
	p.mu.Unlock()
	if j != nil {
		_ = p.db.SetJobState(j.ID, "queued", p.store.Now())
	}
	p.dispatch()
}

// Usage applies a worker's token and turn report.
func (p *Pool) Usage(jobID string, tokens, turns int) {
	if p == nil {
		return
	}
	p.mu.Lock()
	j := p.jobs[jobID]
	p.mu.Unlock()
	if j == nil {
		return
	}
	row, exhausted, err := p.db.Spend(j.JTI, tokens, turns)
	if err != nil {
		return
	}
	p.log.Info("hosted.budget", map[string]any{"sid": j.SID, "jti": j.JTI, "job_id": j.ID})
	if j.Worker != nil {
		_ = j.Worker.Send(map[string]any{"type": "job.budget", "job_id": j.ID, "budget": budgetMap(row)})
	}
	p.send(j.SID, map[string]any{"type": "hosted.status", "job_id": j.ID, "state": j.State, "queue_position": 0, "budget": budgetMap(row)})
	if exhausted {
		p.finish(j, "budget_exhausted", "budget")
	}
}

// ChatAgent forwards a model chunk to the page.
func (p *Pool) ChatAgent(jobID, id string, seq int, text string, done bool) {
	if p == nil {
		return
	}
	p.mu.Lock()
	j := p.jobs[jobID]
	sid := ""
	if j != nil {
		sid = j.SID
	}
	p.mu.Unlock()
	if sid == "" {
		return
	}
	p.send(sid, map[string]any{"type": "chat.agent", "id": id, "seq": seq, "text": text, "done": done})
}

// Done closes a job from the worker.
func (p *Pool) Done(jobID string, ok bool) {
	if p == nil {
		return
	}
	p.mu.Lock()
	j := p.jobs[jobID]
	p.mu.Unlock()
	if j == nil {
		return
	}
	state := "done"
	if !ok {
		state = "failed"
	}
	p.finish(j, state, state)
}

// Tick burns one second of wall-clock budget on running jobs.
func (p *Pool) Tick() {
	if p == nil || p.db == nil {
		return
	}
	p.mu.Lock()
	var running []*job
	for _, j := range p.jobs {
		if j.State == "running" {
			running = append(running, j)
		}
	}
	p.mu.Unlock()
	for _, j := range running {
		row, exhausted, err := p.db.Tick(j.JTI)
		if err != nil || !exhausted {
			continue
		}
		p.send(j.SID, map[string]any{"type": "hosted.status", "job_id": j.ID, "state": "running", "budget": budgetMap(row)})
		p.finish(j, "budget_exhausted", "budget")
	}
}

func (p *Pool) dispatch() {
	p.mu.Lock()
	defer p.mu.Unlock()
	for p.running < p.cfg.HostedMaxConcurrent && len(p.queue) > 0 && len(p.idle) > 0 {
		id := p.queue[0]
		p.queue = p.queue[1:]
		j := p.jobs[id]
		w := p.idle[0]
		p.idle = p.idle[1:]
		if j == nil || j.State != "queued" {
			continue
		}
		token, err := p.store.IssueHostedToken(j.SID)
		if err != nil {
			p.queue = append([]string{id}, p.queue...)
			p.idle = append(p.idle, w)
			break
		}
		j.Token = token
		j.State = "running"
		j.Worker = w
		j.Started = p.store.Now()
		p.workerOf[w] = j
		p.running++
		row, _, _ := loadInvite(p.db.db, j.JTI)
		base := p.cfg.PublicURL
		msg := map[string]any{
			"type": "job.assign", "job_id": j.ID, "app": j.App, "profile": j.Profile, "sid": j.SID,
			"agent_url": base + "/mcp/" + token, "agent_token": token, "budget": budgetMap(row),
		}
		if err := w.Send(msg); err != nil {
			j.State = "queued"
			j.Worker = nil
			j.Token = ""
			p.running--
			p.store.RevokeHostedToken(j.SID)
			delete(p.workerOf, w)
			p.queue = append([]string{id}, p.queue...)
			continue
		}
		_ = p.db.SetJobState(j.ID, "running", p.store.Now())
		p.log.Info("hosted.assigned", map[string]any{"sid": j.SID, "jti": j.JTI, "job_id": j.ID, "app": j.App})
		p.sendLocked(j.SID, map[string]any{"type": "hosted.status", "job_id": j.ID, "state": "running", "queue_position": 0, "budget": budgetMap(row)})
	}
	p.broadcastLocked()
}

func (p *Pool) finish(j *job, state, reason string) {
	p.mu.Lock()
	if j.State != "queued" && j.State != "running" {
		p.mu.Unlock()
		return
	}
	wasRunning := j.State == "running"
	j.State = state
	if wasRunning {
		p.running--
		if p.running < 0 {
			p.running = 0
		}
	}
	p.queue = dropID(p.queue, j.ID)
	w := j.Worker
	if w != nil {
		delete(p.workerOf, w)
		p.idle = append(p.idle, w)
	}
	p.store.RevokeHostedToken(j.SID)
	j.Token = ""
	j.Worker = nil
	p.mu.Unlock()
	_ = p.db.SetJobState(j.ID, state, p.store.Now())
	if w != nil && (reason == "budget" || reason == "cancelled") {
		_ = w.Send(map[string]any{"type": "job.stop", "job_id": j.ID, "reason": reason})
	}
	p.log.Info("hosted.done", map[string]any{"sid": j.SID, "jti": j.JTI, "job_id": j.ID, "status": state})
	p.send(j.SID, map[string]any{"type": "hosted.status", "job_id": j.ID, "state": state, "queue_position": 0})
	p.dispatch()
}

func (p *Pool) fail(sid, jti, code, message string) {
	p.log.Info("hosted.rejected", map[string]any{"sid": sid, "jti": jti, "status": code})
	p.send(sid, map[string]any{"type": "hosted.error", "code": code, "message": message})
}

func (p *Pool) send(sid string, msg any) {
	p.mu.Lock()
	s := p.pages[sid]
	p.mu.Unlock()
	if s != nil {
		_ = s.Send(msg)
	}
}

func (p *Pool) sendLocked(sid string, msg any) {
	if s := p.pages[sid]; s != nil {
		_ = s.Send(msg)
	}
}

func (p *Pool) positionLocked(id string) int {
	n := 0
	for _, q := range p.queue {
		if p.jobs[q] != nil && p.jobs[q].State == "queued" {
			n++
			if q == id {
				return n
			}
		}
	}
	return 0
}

func (p *Pool) broadcastLocked() {
	n := 0
	for _, q := range p.queue {
		j := p.jobs[q]
		if j == nil || j.State != "queued" {
			continue
		}
		n++
		p.sendLocked(j.SID, map[string]any{"type": "hosted.status", "job_id": j.ID, "state": "queued", "queue_position": n})
	}
}

func budgetMap(row InviteRow) map[string]any {
	m := map[string]any{}
	if row.TokensLeft != nil {
		m["tokens"] = *row.TokensLeft
	}
	if row.TurnsLeft != nil {
		m["turns"] = *row.TurnsLeft
	}
	if row.MinutesLeft != nil {
		m["minutes"] = *row.MinutesLeft
	}
	return m
}

func dropID(ids []string, id string) []string {
	out := ids[:0]
	for _, x := range ids {
		if x != id {
			out = append(out, x)
		}
	}
	return out
}

func dropSender(ss []Sender, s Sender) []Sender {
	out := ss[:0]
	for _, x := range ss {
		if x != s {
			out = append(out, x)
		}
	}
	return out
}

func newID(prefix string) string {
	var b [9]byte
	_, _ = rand.Read(b[:])
	return prefix + base64.RawURLEncoding.EncodeToString(b[:])
}

func sha256Sum(s string) [32]byte {
	return sha256.Sum256([]byte(s))
}
