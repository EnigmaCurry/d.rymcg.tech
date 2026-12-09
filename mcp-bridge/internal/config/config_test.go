package config

import (
	"strings"
	"testing"
	"time"
)

func baseEnv() []string {
	return []string{
		"BRIDGE_PUBLIC_URL=https://bridge.example.com",
		"BRIDGE_ALLOWED_ORIGINS=https://pages.example.com",
	}
}

func TestLoadDefaults(t *testing.T) {
	cfg, err := Load(baseEnv())
	if err != nil {
		t.Fatal(err)
	}
	if cfg.Listen != ":8080" || !cfg.RequireApproval || !cfg.AgentURLToken || !cfg.LegacyLenient {
		t.Fatalf("defaults: %+v", cfg)
	}
	if cfg.SessionTTL != 8*time.Hour || cfg.IdleTimeout != time.Hour || cfg.UnpairedIdle != 600*time.Second {
		t.Fatalf("timeouts: ttl=%s idle=%s unpaired=%s", cfg.SessionTTL, cfg.IdleTimeout, cfg.UnpairedIdle)
	}
	if cfg.MaxSessions != 500 || cfg.MaxFrameBytes != 262144 {
		t.Fatalf("limits: %+v", cfg)
	}
	if !cfg.OriginAllowed("https://pages.example.com") {
		t.Fatal("origin should be allowed")
	}
	if cfg.OriginAllowed("https://evil.example") || cfg.OriginAllowed("null") || cfg.OriginAllowed("") {
		t.Fatal("origin should be rejected")
	}
	if cfg.OriginAllowed("http://127.0.0.1:8080") {
		t.Fatal("loopback is off unless BRIDGE_ALLOW_LOOPBACK_ORIGINS=true")
	}
	if cfg.AgentOriginAllowed("https://pages.example.com") {
		t.Fatal("empty agent allowlist must refuse every origin")
	}
}

func TestLoadRequires(t *testing.T) {
	if _, err := Load(nil); err == nil {
		t.Fatal("expected error")
	}
	env := baseEnv()
	env[0] = "BRIDGE_PUBLIC_URL=http://mcp-bridge.example"
	if _, err := Load(env); err == nil || !strings.Contains(err.Error(), "https") {
		t.Fatalf("http url: %v", err)
	}
	env = append(baseEnv(), "BRIDGE_DEV=true")
	env[0] = "BRIDGE_PUBLIC_URL=http://127.0.0.1:8080"
	if _, err := Load(env); err != nil {
		t.Fatal(err)
	}
}

func TestTTLOrder(t *testing.T) {
	env := append(baseEnv(), "BRIDGE_UNPAIRED_IDLE_TIMEOUT_S=5000", "BRIDGE_IDLE_TIMEOUT_S=1000", "BRIDGE_SESSION_TTL_S=100")
	if _, err := Load(env); err == nil {
		t.Fatal("expected ttl order error")
	}
}

func TestWildcardOriginRejected(t *testing.T) {
	env := []string{
		"BRIDGE_PUBLIC_URL=https://mcp.example.com",
		"BRIDGE_ALLOWED_ORIGINS=*",
	}
	if _, err := Load(env); err == nil {
		t.Fatal("expected wildcard rejection")
	}
}

func TestLoopbackOrigins(t *testing.T) {
	off, err := Load(append(baseEnv(), "BRIDGE_ALLOW_LOOPBACK_ORIGINS=false"))
	if err != nil {
		t.Fatal(err)
	}
	on, err := Load(append(baseEnv(), "BRIDGE_ALLOW_LOOPBACK_ORIGINS=true"))
	if err != nil {
		t.Fatal(err)
	}
	allowed := []string{
		"http://localhost:8080",
		"http://localhost:1",
		"http://localhost",
		"http://127.0.0.1:5500",
		"http://127.0.0.1",
		"http://[::1]:9999",
		"http://[::1]",
		"http://LOCALHOST:3000",
	}
	for _, origin := range allowed {
		if off.OriginAllowed(origin) {
			t.Fatalf("flag off accepted %s", origin)
		}
		if !on.OriginAllowed(origin) {
			t.Fatalf("flag on rejected %s", origin)
		}
	}
	rejected := []string{
		"https://localhost:8080",
		"https://127.0.0.1:8080",
		"https://[::1]:8080",
		"http://localhost.example.com",
		"http://127.0.0.1.example.com",
		"http://127.0.0.2:8080",
		"http://[::2]:8080",
		"http://0.0.0.0:8080",
		"http://localhost:8080/demo",
		"http://user@localhost:8080",
		"http://localhost:0",
		"http://localhost:65536",
		"null",
		"",
	}
	for _, origin := range rejected {
		if on.OriginAllowed(origin) {
			t.Fatalf("flag on accepted %s", origin)
		}
	}
	if !on.OriginAllowed("https://pages.example.com") {
		t.Fatal("exact allowlist entry should still match")
	}
	if on.OriginAllowed("https://other.example.com") {
		t.Fatal("unlisted origin")
	}
}

func TestOriginExactPort(t *testing.T) {
	cfg, err := Load([]string{
		"BRIDGE_PUBLIC_URL=https://mcp.example.com",
		"BRIDGE_ALLOWED_ORIGINS=https://pages.example:8443",
	})
	if err != nil {
		t.Fatal(err)
	}
	if !cfg.OriginAllowed("https://pages.example:8443") {
		t.Fatal("port should match")
	}
	if cfg.OriginAllowed("https://pages.example") {
		t.Fatal("implicit port is a different origin")
	}
}
