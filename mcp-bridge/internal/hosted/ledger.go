package hosted

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/base64"
	"errors"
	"time"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/invite"

	_ "modernc.org/sqlite"
)

// Ledger is the hosted-pool SQLite file. BYO mode never opens one.
type Ledger struct {
	db *sql.DB
}

// InviteRow is one redeemed invite.
type InviteRow struct {
	JTI           string
	App           string
	Profile       string
	Exp           int64
	MaxBindings   int
	TokensLeft    *int
	TurnsLeft     *int
	MinutesLeft   *int
	SecondsLeft   *int
	BoundIPPrefix string
	IPShift       bool
}

// Open creates or opens the ledger and migrates the schema.
func Open(path string) (*Ledger, error) {
	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	if _, err := db.Exec(`
CREATE TABLE IF NOT EXISTS invite (
  jti TEXT PRIMARY KEY,
  app TEXT NOT NULL,
  profile TEXT NOT NULL,
  exp INTEGER NOT NULL,
  max_bindings INTEGER NOT NULL,
  tokens_left INTEGER,
  turns_left INTEGER,
  seconds_left INTEGER,
  bound_ip_prefix TEXT NOT NULL DEFAULT '',
  ip_shift INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS invite_binding (
  jti TEXT NOT NULL,
  secret_hash BLOB NOT NULL,
  PRIMARY KEY (jti, secret_hash)
);
CREATE TABLE IF NOT EXISTS revocation (
  jti TEXT PRIMARY KEY,
  revoked_at INTEGER NOT NULL,
  reason TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS job (
  job_id TEXT PRIMARY KEY,
  jti TEXT NOT NULL,
  sid TEXT NOT NULL,
  state TEXT NOT NULL,
  enqueued_at INTEGER NOT NULL,
  started_at INTEGER,
  finished_at INTEGER
);`); err != nil {
		db.Close()
		return nil, err
	}
	return &Ledger{db: db}, nil
}

func (l *Ledger) Close() error {
	if l == nil || l.db == nil {
		return nil
	}
	return l.db.Close()
}

// ErrRedeemed means another browser already holds the only binding.
var ErrRedeemed = errors.New("redeemed")

// ErrRevoked means the jti is on the revocation list.
var ErrRevoked = errors.New("revoked")

// BindResult is a successful redeem or resume.
type BindResult struct {
	Row       InviteRow
	NewSecret string
	IPShift   bool
}

// Bind creates or resumes a browser binding. secret is empty on first use.
// A wrong secret never consumes a new binding.
func (l *Ledger) Bind(c invite.Claims, secret, ipPrefix string, now time.Time) (BindResult, error) {
	var out BindResult
	tx, err := l.db.Begin()
	if err != nil {
		return out, err
	}
	defer tx.Rollback()
	var revoked int
	if err := tx.QueryRow(`SELECT COUNT(1) FROM revocation WHERE jti = ?`, c.JTI).Scan(&revoked); err != nil {
		return out, err
	}
	if revoked > 0 {
		return out, ErrRevoked
	}
	row, ok, err := loadInvite(tx, c.JTI)
	if err != nil {
		return out, err
	}
	sum := sha256.Sum256([]byte(secret))
	if !ok {
		sec, hash, err := newSecret()
		if err != nil {
			return out, err
		}
		seconds := minutesToSeconds(c.Budget.Minutes)
		if _, err := tx.Exec(`INSERT INTO invite
			(jti, app, profile, exp, max_bindings, tokens_left, turns_left, seconds_left, bound_ip_prefix, ip_shift, created_at)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)`,
			c.JTI, c.App, c.Profile, c.Exp, c.Max, ptrOrNil(c.Budget.Tokens), ptrOrNil(c.Budget.Turns), ptrOrNil(seconds), ipPrefix, now.Unix()); err != nil {
			return out, err
		}
		if _, err := tx.Exec(`INSERT INTO invite_binding (jti, secret_hash) VALUES (?, ?)`, c.JTI, hash[:]); err != nil {
			return out, err
		}
		if err := tx.Commit(); err != nil {
			return out, err
		}
		row, _, _ = loadInvite(l.db, c.JTI)
		out.Row = row
		out.NewSecret = sec
		return out, nil
	}
	if now.Unix() >= row.Exp {
		return out, errors.New("expired")
	}
	n, err := bindingCount(tx, c.JTI)
	if err != nil {
		return out, err
	}
	if secret == "" {
		if n >= row.MaxBindings {
			return out, ErrRedeemed
		}
		sec, hash, err := newSecret()
		if err != nil {
			return out, err
		}
		if _, err := tx.Exec(`INSERT INTO invite_binding (jti, secret_hash) VALUES (?, ?)`, c.JTI, hash[:]); err != nil {
			return out, err
		}
		if err := tx.Commit(); err != nil {
			return out, err
		}
		row, _, _ = loadInvite(l.db, c.JTI)
		out.Row = row
		out.NewSecret = sec
		return out, nil
	}
	okHash, err := hashMatches(tx, c.JTI, sum[:])
	if err != nil {
		return out, err
	}
	if !okHash {
		if n >= row.MaxBindings {
			return out, ErrRedeemed
		}
		return out, ErrRedeemed
	}
	shift := row.BoundIPPrefix != "" && ipPrefix != "" && row.BoundIPPrefix != ipPrefix
	if shift && !row.IPShift {
		if _, err := tx.Exec(`UPDATE invite SET ip_shift = 1 WHERE jti = ?`, c.JTI); err != nil {
			return out, err
		}
	}
	if err := tx.Commit(); err != nil {
		return out, err
	}
	row, _, _ = loadInvite(l.db, c.JTI)
	out.Row = row
	out.IPShift = shift || row.IPShift
	return out, nil
}

// RollbackFirst removes a jti that was just inserted and has no finished job.
// Used when the queue is full on the first redemption.
func (l *Ledger) RollbackFirst(jti string) error {
	tx, err := l.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var n int
	if err := tx.QueryRow(`SELECT COUNT(1) FROM job WHERE jti = ?`, jti).Scan(&n); err != nil {
		return err
	}
	if n > 0 {
		return tx.Commit()
	}
	if _, err := tx.Exec(`DELETE FROM invite_binding WHERE jti = ?`, jti); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM invite WHERE jti = ?`, jti); err != nil {
		return err
	}
	return tx.Commit()
}

// Revoke inserts a jti. It survives restarts.
func (l *Ledger) Revoke(jti, reason string, now time.Time) error {
	_, err := l.db.Exec(`INSERT INTO revocation (jti, revoked_at, reason) VALUES (?, ?, ?)
		ON CONFLICT(jti) DO UPDATE SET revoked_at = excluded.revoked_at, reason = excluded.reason`, jti, now.Unix(), reason)
	return err
}

// Spend subtracts usage. A nil budget dimension is unlimited and stays nil.
func (l *Ledger) Spend(jti string, tokens, turns int) (InviteRow, bool, error) {
	tx, err := l.db.Begin()
	if err != nil {
		return InviteRow{}, false, err
	}
	defer tx.Rollback()
	row, ok, err := loadInvite(tx, jti)
	if err != nil || !ok {
		return InviteRow{}, false, err
	}
	exhausted := false
	if row.TokensLeft != nil {
		left := *row.TokensLeft - tokens
		if left < 0 {
			left = 0
		}
		row.TokensLeft = &left
		if left == 0 {
			exhausted = true
		}
	}
	if row.TurnsLeft != nil {
		left := *row.TurnsLeft - turns
		if left < 0 {
			left = 0
		}
		row.TurnsLeft = &left
		if left == 0 {
			exhausted = true
		}
	}
	if _, err := tx.Exec(`UPDATE invite SET tokens_left = ?, turns_left = ? WHERE jti = ?`,
		ptrOrNil(row.TokensLeft), ptrOrNil(row.TurnsLeft), jti); err != nil {
		return InviteRow{}, false, err
	}
	if err := tx.Commit(); err != nil {
		return InviteRow{}, false, err
	}
	return row, exhausted, nil
}

// Tick subtracts one second of wall clock from a running invite.
func (l *Ledger) Tick(jti string) (InviteRow, bool, error) {
	tx, err := l.db.Begin()
	if err != nil {
		return InviteRow{}, false, err
	}
	defer tx.Rollback()
	row, ok, err := loadInvite(tx, jti)
	if err != nil || !ok || row.SecondsLeft == nil {
		if err := tx.Commit(); err != nil {
			return row, false, err
		}
		return row, false, nil
	}
	left := *row.SecondsLeft - 1
	if left < 0 {
		left = 0
	}
	row.SecondsLeft = &left
	mins := (left + 59) / 60
	row.MinutesLeft = &mins
	exhausted := left == 0
	if _, err := tx.Exec(`UPDATE invite SET seconds_left = ? WHERE jti = ?`, left, jti); err != nil {
		return InviteRow{}, false, err
	}
	if err := tx.Commit(); err != nil {
		return InviteRow{}, false, err
	}
	return row, exhausted, nil
}

// PutJob records a job row.
func (l *Ledger) PutJob(id, jti, sid, state string, now time.Time) error {
	_, err := l.db.Exec(`INSERT INTO job (job_id, jti, sid, state, enqueued_at) VALUES (?, ?, ?, ?, ?)`,
		id, jti, sid, state, now.Unix())
	return err
}

// SetJobState updates a job.
func (l *Ledger) SetJobState(id, state string, now time.Time) error {
	switch state {
	case "running":
		_, err := l.db.Exec(`UPDATE job SET state = ?, started_at = ? WHERE job_id = ?`, state, now.Unix(), id)
		return err
	case "done", "failed", "cancelled", "budget_exhausted":
		_, err := l.db.Exec(`UPDATE job SET state = ?, finished_at = ? WHERE job_id = ?`, state, now.Unix(), id)
		return err
	default:
		_, err := l.db.Exec(`UPDATE job SET state = ? WHERE job_id = ?`, state, id)
		return err
	}
}

func loadInvite(q interface {
	QueryRow(string, ...any) *sql.Row
}, jti string) (InviteRow, bool, error) {
	var row InviteRow
	var tokens, turns, seconds sql.NullInt64
	var shift int
	err := q.QueryRow(`SELECT jti, app, profile, exp, max_bindings, tokens_left, turns_left, seconds_left, bound_ip_prefix, ip_shift
		FROM invite WHERE jti = ?`, jti).Scan(&row.JTI, &row.App, &row.Profile, &row.Exp, &row.MaxBindings, &tokens, &turns, &seconds, &row.BoundIPPrefix, &shift)
	if errors.Is(err, sql.ErrNoRows) {
		return InviteRow{}, false, nil
	}
	if err != nil {
		return InviteRow{}, false, err
	}
	row.TokensLeft = nullInt(tokens)
	row.TurnsLeft = nullInt(turns)
	row.SecondsLeft = nullInt(seconds)
	if row.SecondsLeft != nil {
		m := (*row.SecondsLeft + 59) / 60
		row.MinutesLeft = &m
	}
	row.IPShift = shift != 0
	return row, true, nil
}

func bindingCount(tx *sql.Tx, jti string) (int, error) {
	var n int
	err := tx.QueryRow(`SELECT COUNT(1) FROM invite_binding WHERE jti = ?`, jti).Scan(&n)
	return n, err
}

func hashMatches(tx *sql.Tx, jti string, sum []byte) (bool, error) {
	rows, err := tx.Query(`SELECT secret_hash FROM invite_binding WHERE jti = ?`, jti)
	if err != nil {
		return false, err
	}
	defer rows.Close()
	matched := false
	for rows.Next() {
		var h []byte
		if err := rows.Scan(&h); err != nil {
			return false, err
		}
		if len(h) == len(sum) && subtle.ConstantTimeCompare(h, sum) == 1 {
			matched = true
		}
	}
	return matched, rows.Err()
}

func newSecret() (string, [32]byte, error) {
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return "", [32]byte{}, err
	}
	enc := base64.RawURLEncoding.EncodeToString(raw)
	return enc, sha256.Sum256([]byte(enc)), nil
}

func minutesToSeconds(m *int) *int {
	if m == nil {
		return nil
	}
	s := *m * 60
	return &s
}

func ptrOrNil(p *int) any {
	if p == nil {
		return nil
	}
	return *p
}

func nullInt(n sql.NullInt64) *int {
	if !n.Valid {
		return nil
	}
	v := int(n.Int64)
	return &v
}
