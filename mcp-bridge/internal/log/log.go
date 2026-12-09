// Package log writes JSON lines and drops secret-bearing fields.
package log

import (
	"encoding/json"
	"io"
	"regexp"
	"strings"
	"sync"
	"time"
)

var pathToken = regexp.MustCompile(`/mcp/[A-Za-z0-9_-]{43}`)

var forbidden = map[string]bool{
	"agent_token": true, "page_secret": true, "authorization": true,
	"arguments": true, "args": true, "result": true, "body": true, "token": true,
}

// Logger writes one JSON object per event.
type Logger struct {
	mu  sync.Mutex
	out io.Writer
	min int
}

// New returns a logger. level is debug, info, warn, or error.
func New(w io.Writer, level string) *Logger {
	return &Logger{out: w, min: levelRank(level)}
}

func levelRank(level string) int {
	switch strings.ToLower(level) {
	case "debug":
		return 0
	case "info":
		return 1
	case "warn":
		return 2
	case "error":
		return 3
	default:
		return 1
	}
}

// Event writes one record when level is enabled. Forbidden keys are dropped.
// String values have /mcp/<token> rewritten to /mcp/<redacted>.
func (l *Logger) Event(level, event string, fields map[string]any) {
	if l == nil || levelRank(level) < l.min {
		return
	}
	rec := map[string]any{
		"ts":    time.Now().UTC().Format(time.RFC3339Nano),
		"level": level,
		"event": event,
	}
	for k, v := range fields {
		if forbidden[strings.ToLower(k)] || v == nil {
			continue
		}
		if s, ok := v.(string); ok {
			if s == "" {
				continue
			}
			v = Redact(s)
		}
		rec[k] = v
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	enc := json.NewEncoder(l.out)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(rec)
}

func (l *Logger) Debug(event string, fields map[string]any) { l.Event("debug", event, fields) }
func (l *Logger) Info(event string, fields map[string]any)  { l.Event("info", event, fields) }
func (l *Logger) Warn(event string, fields map[string]any)  { l.Event("warn", event, fields) }
func (l *Logger) Error(event string, fields map[string]any) { l.Event("error", event, fields) }

// Redact rewrites a token embedded in an MCP path.
func Redact(s string) string {
	return pathToken.ReplaceAllString(s, "/mcp/<redacted>")
}
