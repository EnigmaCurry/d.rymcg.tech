package log

import (
	"bytes"
	"strings"
	"testing"
)

func TestRedactDropsSecrets(t *testing.T) {
	var buf bytes.Buffer
	l := New(&buf, "debug")
	token := strings.Repeat("a", 43)
	l.Info("agent.request", map[string]any{
		"sid":           "sidvalue",
		"path":          "/mcp/" + token,
		"agent_token":   token,
		"page_secret":   token,
		"authorization": "Bearer " + token,
		"arguments":     map[string]any{"color": "red"},
		"result":        "secret result",
	})
	out := buf.String()
	if strings.Contains(out, token) {
		t.Fatalf("token leaked: %s", out)
	}
	if strings.Contains(out, "secret result") || strings.Contains(out, "Bearer") {
		t.Fatalf("secret field leaked: %s", out)
	}
	if !strings.Contains(out, "/mcp/<redacted>") || !strings.Contains(out, "sidvalue") {
		t.Fatalf("expected redacted path and sid: %s", out)
	}
}

func TestLevelFilter(t *testing.T) {
	var buf bytes.Buffer
	l := New(&buf, "warn")
	l.Info("page.hello", map[string]any{"sid": "abc"})
	l.Warn("page.refused", map[string]any{"reason": "origin"})
	if strings.Contains(buf.String(), "page.hello") {
		t.Fatal("info should be filtered")
	}
	if !strings.Contains(buf.String(), "page.refused") {
		t.Fatal("warn missing")
	}
}
