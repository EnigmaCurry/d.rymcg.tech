// Package config loads bridge settings from the environment and fails fast.
package config

import (
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"net"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// Config is the process configuration. Durations are derived from the *_S env vars.
type Config struct {
	Listen               string
	PublicURL            string
	AllowedOrigins       []string
	AllowLoopbackOrigins bool
	AgentAllowedOrigins  []string
	AgentCORSOrigins     []string
	AgentURLToken        bool
	RequireApproval      bool
	HelloTimeout         time.Duration
	PingInterval         time.Duration
	PingTimeout          time.Duration
	SessionTTL           time.Duration
	IdleTimeout          time.Duration
	UnpairedIdle         time.Duration
	PageGrace            time.Duration
	PageWait             time.Duration
	CallTimeout          time.Duration
	ApprovalHold         time.Duration
	ApprovalTimeout      time.Duration
	Tombstone            time.Duration
	MaxSessions          int
	MaxSessionsPerIP     int
	MaxInflightCalls     int
	MaxFrameBytes        int
	MaxHTTPBodyBytes     int
	MaxArgsBytes         int
	MaxResultBytes       int
	MaxTools             int
	MaxSchemaBytes       int
	ControlBurst         float64
	ControlPerSecond     float64
	AgentReqPerMin       int
	IPReqPerMin          int
	AuthFailPerMin       int
	TrustProxyHeader     string
	TrustedProxies       []*net.IPNet
	LegacyLenient        bool
	StrictModernHeaders  bool
	LogLevel             string
	Dev                  bool
	HostedPool           bool
	InvitePubKey         []byte
	WorkerAuthHash       []byte
	HostedDB             string
	HostedMaxConcurrent  int
	HostedMaxQueue       int
}

// Load parses environ entries ("KEY=value") into a Config.
func Load(environ []string) (*Config, error) {
	env := map[string]string{}
	for _, e := range environ {
		k, v, ok := strings.Cut(e, "=")
		if ok {
			env[k] = v
		}
	}
	c := &Config{}
	var err error
	c.Listen = strings.TrimSpace(env["BRIDGE_LISTEN"])
	if c.Listen == "" {
		c.Listen = ":8080"
	}
	if c.Dev, err = envBool(env, "BRIDGE_DEV", false); err != nil {
		return nil, err
	}
	if c.PublicURL, err = parsePublicURL(env["BRIDGE_PUBLIC_URL"], c.Dev); err != nil {
		return nil, err
	}
	if c.AllowedOrigins, err = parseOrigins(env["BRIDGE_ALLOWED_ORIGINS"], true); err != nil {
		return nil, fmt.Errorf("BRIDGE_ALLOWED_ORIGINS: %w", err)
	}
	if len(c.AllowedOrigins) == 0 {
		return nil, fmt.Errorf("BRIDGE_ALLOWED_ORIGINS is required and must not be empty")
	}
	if c.AllowLoopbackOrigins, err = envBool(env, "BRIDGE_ALLOW_LOOPBACK_ORIGINS", false); err != nil {
		return nil, err
	}
	if c.AgentAllowedOrigins, err = parseOrigins(env["BRIDGE_AGENT_ALLOWED_ORIGINS"], false); err != nil {
		return nil, fmt.Errorf("BRIDGE_AGENT_ALLOWED_ORIGINS: %w", err)
	}
	if c.AgentCORSOrigins, err = parseOrigins(env["BRIDGE_AGENT_CORS_ORIGINS"], false); err != nil {
		return nil, fmt.Errorf("BRIDGE_AGENT_CORS_ORIGINS: %w", err)
	}
	if c.AgentURLToken, err = envBool(env, "BRIDGE_AGENT_URL_TOKEN", true); err != nil {
		return nil, err
	}
	if c.RequireApproval, err = envBool(env, "BRIDGE_REQUIRE_APPROVAL", true); err != nil {
		return nil, err
	}
	if c.LegacyLenient, err = envBool(env, "BRIDGE_LEGACY_LENIENT", true); err != nil {
		return nil, err
	}
	if c.StrictModernHeaders, err = envBool(env, "BRIDGE_STRICT_MODERN_HEADERS", false); err != nil {
		return nil, err
	}
	if c.HelloTimeout, err = envSeconds(env, "BRIDGE_HELLO_TIMEOUT_S", 10, false); err != nil {
		return nil, err
	}
	if c.PingInterval, err = envSeconds(env, "BRIDGE_PING_INTERVAL_S", 25, false); err != nil {
		return nil, err
	}
	if c.PingTimeout, err = envSeconds(env, "BRIDGE_PING_TIMEOUT_S", 20, false); err != nil {
		return nil, err
	}
	if c.SessionTTL, err = envSeconds(env, "BRIDGE_SESSION_TTL_S", 28800, false); err != nil {
		return nil, err
	}
	if c.IdleTimeout, err = envSeconds(env, "BRIDGE_IDLE_TIMEOUT_S", 3600, false); err != nil {
		return nil, err
	}
	if c.UnpairedIdle, err = envSeconds(env, "BRIDGE_UNPAIRED_IDLE_TIMEOUT_S", 600, false); err != nil {
		return nil, err
	}
	if c.PageGrace, err = envSeconds(env, "BRIDGE_PAGE_GRACE_S", 300, false); err != nil {
		return nil, err
	}
	if c.PageWait, err = envSeconds(env, "BRIDGE_PAGE_WAIT_S", 20, true); err != nil {
		return nil, err
	}
	if c.CallTimeout, err = envSeconds(env, "BRIDGE_CALL_TIMEOUT_S", 30, false); err != nil {
		return nil, err
	}
	if c.ApprovalHold, err = envSeconds(env, "BRIDGE_APPROVAL_HOLD_S", 25, false); err != nil {
		return nil, err
	}
	if c.ApprovalTimeout, err = envSeconds(env, "BRIDGE_APPROVAL_TIMEOUT_S", 120, false); err != nil {
		return nil, err
	}
	if c.Tombstone, err = envSeconds(env, "BRIDGE_TOMBSTONE_S", 60, true); err != nil {
		return nil, err
	}
	ints := []struct {
		dst *int
		key string
		def int
	}{
		{&c.MaxSessions, "BRIDGE_MAX_SESSIONS", 500},
		{&c.MaxSessionsPerIP, "BRIDGE_MAX_SESSIONS_PER_IP", 10},
		{&c.MaxInflightCalls, "BRIDGE_MAX_INFLIGHT_CALLS", 4},
		{&c.MaxFrameBytes, "BRIDGE_MAX_FRAME_BYTES", 262144},
		{&c.MaxHTTPBodyBytes, "BRIDGE_MAX_HTTP_BODY_BYTES", 262144},
		{&c.MaxArgsBytes, "BRIDGE_MAX_ARGS_BYTES", 65536},
		{&c.MaxResultBytes, "BRIDGE_MAX_RESULT_BYTES", 262144},
		{&c.MaxTools, "BRIDGE_MAX_TOOLS", 64},
		{&c.MaxSchemaBytes, "BRIDGE_MAX_SCHEMA_BYTES", 8192},
		{&c.AgentReqPerMin, "BRIDGE_AGENT_REQ_PER_MIN", 120},
		{&c.IPReqPerMin, "BRIDGE_IP_REQ_PER_MIN", 300},
		{&c.AuthFailPerMin, "BRIDGE_AUTH_FAIL_PER_MIN", 20},
	}
	for _, item := range ints {
		v, err := envInt(env, item.key, item.def)
		if err != nil {
			return nil, err
		}
		if v <= 0 {
			return nil, fmt.Errorf("%s must be > 0", item.key)
		}
		*item.dst = v
	}
	burst, err := envInt(env, "BRIDGE_CONTROL_BURST", 30)
	if err != nil || burst <= 0 {
		return nil, fmt.Errorf("BRIDGE_CONTROL_BURST must be > 0")
	}
	per, err := envInt(env, "BRIDGE_CONTROL_PER_S", 2)
	if err != nil || per <= 0 {
		return nil, fmt.Errorf("BRIDGE_CONTROL_PER_S must be > 0")
	}
	c.ControlBurst = float64(burst)
	c.ControlPerSecond = float64(per)
	c.TrustProxyHeader = strings.TrimSpace(env["BRIDGE_TRUST_PROXY_HEADER"])
	if _, ok := env["BRIDGE_TRUST_PROXY_HEADER"]; !ok {
		c.TrustProxyHeader = "X-Real-IP"
	}
	proxies := env["BRIDGE_TRUSTED_PROXIES"]
	if _, ok := env["BRIDGE_TRUSTED_PROXIES"]; !ok {
		proxies = "172.16.0.0/12"
	}
	if c.TrustedProxies, err = parseCIDRs(proxies); err != nil {
		return nil, fmt.Errorf("BRIDGE_TRUSTED_PROXIES: %w", err)
	}
	c.LogLevel = strings.ToLower(strings.TrimSpace(env["BRIDGE_LOG_LEVEL"]))
	if c.LogLevel == "" {
		c.LogLevel = "info"
	}
	switch c.LogLevel {
	case "debug", "info", "warn", "error":
	default:
		return nil, fmt.Errorf("BRIDGE_LOG_LEVEL must be debug, info, warn, or error")
	}
	if c.UnpairedIdle > c.IdleTimeout || c.IdleTimeout > c.SessionTTL {
		return nil, fmt.Errorf("require UNPAIRED_IDLE_TIMEOUT <= IDLE_TIMEOUT <= SESSION_TTL")
	}
	if c.ApprovalTimeout < c.ApprovalHold {
		return nil, fmt.Errorf("BRIDGE_APPROVAL_TIMEOUT_S must be >= BRIDGE_APPROVAL_HOLD_S")
	}
	if c.HostedPool, err = envBool(env, "BRIDGE_HOSTED_POOL", false); err != nil {
		return nil, err
	}
	if c.HostedMaxConcurrent, err = envInt(env, "BRIDGE_HOSTED_MAX_CONCURRENT", 2); err != nil || c.HostedMaxConcurrent <= 0 {
		return nil, fmt.Errorf("BRIDGE_HOSTED_MAX_CONCURRENT must be > 0")
	}
	if c.HostedMaxQueue, err = envInt(env, "BRIDGE_HOSTED_MAX_QUEUE", 20); err != nil || c.HostedMaxQueue <= 0 {
		return nil, fmt.Errorf("BRIDGE_HOSTED_MAX_QUEUE must be > 0")
	}
	c.HostedDB = strings.TrimSpace(env["BRIDGE_HOSTED_DB"])
	if raw := strings.TrimSpace(env["BRIDGE_INVITE_PUBKEY"]); raw != "" {
		key, err := decodeKey(raw, 32)
		if err != nil {
			return nil, fmt.Errorf("BRIDGE_INVITE_PUBKEY: %w", err)
		}
		c.InvitePubKey = key
	}
	if raw := strings.TrimSpace(env["BRIDGE_WORKER_AUTH_HASH"]); raw != "" {
		sum, err := decodeKey(raw, 32)
		if err != nil {
			return nil, fmt.Errorf("BRIDGE_WORKER_AUTH_HASH: %w", err)
		}
		c.WorkerAuthHash = sum
	}
	if c.HostedPool {
		if len(c.InvitePubKey) != 32 {
			return nil, fmt.Errorf("BRIDGE_INVITE_PUBKEY is required when BRIDGE_HOSTED_POOL=true")
		}
		if len(c.WorkerAuthHash) != 32 {
			return nil, fmt.Errorf("BRIDGE_WORKER_AUTH_HASH is required when BRIDGE_HOSTED_POOL=true")
		}
		if c.HostedDB == "" {
			return nil, fmt.Errorf("BRIDGE_HOSTED_DB is required when BRIDGE_HOSTED_POOL=true")
		}
	}
	return c, nil
}

func decodeKey(raw string, n int) ([]byte, error) {
	raw = strings.TrimSpace(raw)
	if b, err := base64.RawURLEncoding.DecodeString(raw); err == nil && len(b) == n {
		return b, nil
	}
	if b, err := base64.StdEncoding.DecodeString(raw); err == nil && len(b) == n {
		return b, nil
	}
	if len(raw) == n*2 {
		b, err := hex.DecodeString(raw)
		if err == nil && len(b) == n {
			return b, nil
		}
	}
	return nil, fmt.Errorf("want %d bytes as base64url or hex", n)
}

// OriginAllowed reports whether origin may open the page socket.
// Allowlisted origins match exactly. When AllowLoopbackOrigins is set,
// http://localhost, http://127.0.0.1, and http://[::1] are also accepted
// on any port.
func (c *Config) OriginAllowed(origin string) bool {
	if originIn(c.AllowedOrigins, origin) {
		return true
	}
	return c.AllowLoopbackOrigins && loopbackOrigin(origin)
}

// loopbackOrigin is an http origin whose host is localhost, 127.0.0.1, or ::1.
// The port may be omitted or any TCP port. https and other hosts are rejected.
func loopbackOrigin(raw string) bool {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || !strings.EqualFold(u.Scheme, "http") || u.Host == "" {
		return false
	}
	if u.RawQuery != "" || u.User != nil || u.Fragment != "" || (u.Path != "" && u.Path != "/") {
		return false
	}
	switch strings.ToLower(u.Hostname()) {
	case "localhost", "127.0.0.1", "::1":
	default:
		return false
	}
	if port := u.Port(); port != "" {
		n, err := strconv.Atoi(port)
		if err != nil || n < 1 || n > 65535 {
			return false
		}
	}
	return true
}

// AgentOriginAllowed reports whether an agent request's Origin is allowed.
// A request with no Origin does not call this.
func (c *Config) AgentOriginAllowed(origin string) bool {
	return originIn(c.AgentAllowedOrigins, origin)
}

// CORSOrigin reports whether origin may receive CORS headers.
func (c *Config) CORSOrigin(origin string) bool {
	return originIn(c.AgentCORSOrigins, origin)
}

func originIn(list []string, origin string) bool {
	norm, err := normalizeOrigin(origin)
	if err != nil {
		return false
	}
	for _, item := range list {
		if item == norm {
			return true
		}
	}
	return false
}

func parsePublicURL(raw string, dev bool) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return "", fmt.Errorf("BRIDGE_PUBLIC_URL is required")
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme == "" || u.Host == "" {
		return "", fmt.Errorf("BRIDGE_PUBLIC_URL must be an absolute URL")
	}
	if u.RawQuery != "" || u.User != nil || (u.Path != "" && u.Path != "/") {
		return "", fmt.Errorf("BRIDGE_PUBLIC_URL must be an origin with no path")
	}
	if u.Scheme != "https" && !(dev && u.Scheme == "http") {
		return "", fmt.Errorf("BRIDGE_PUBLIC_URL must be https:// (or http:// with BRIDGE_DEV=true)")
	}
	return u.Scheme + "://" + u.Host, nil
}

func parseOrigins(raw string, required bool) ([]string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		if required {
			return nil, fmt.Errorf("must not be empty")
		}
		return nil, nil
	}
	if raw == "*" {
		return nil, fmt.Errorf("wildcard is not allowed")
	}
	var out []string
	for _, part := range strings.Split(raw, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		norm, err := normalizeOrigin(part)
		if err != nil {
			return nil, err
		}
		out = append(out, norm)
	}
	return out, nil
}

func normalizeOrigin(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" || strings.EqualFold(raw, "null") || raw == "*" {
		return "", fmt.Errorf("invalid origin %q", raw)
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme == "" || u.Host == "" {
		return "", fmt.Errorf("invalid origin %q", raw)
	}
	if u.Scheme != "http" && u.Scheme != "https" {
		return "", fmt.Errorf("invalid origin %q", raw)
	}
	if u.RawQuery != "" || u.User != nil || (u.Path != "" && u.Path != "/") || u.Fragment != "" {
		return "", fmt.Errorf("origin %q must not include a path, query, or user", raw)
	}
	return strings.ToLower(u.Scheme) + "://" + strings.ToLower(u.Host), nil
}

func parseCIDRs(raw string) ([]*net.IPNet, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil, nil
	}
	var out []*net.IPNet
	for _, part := range strings.Split(raw, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		_, n, err := net.ParseCIDR(part)
		if err != nil {
			return nil, fmt.Errorf("invalid CIDR %q", part)
		}
		out = append(out, n)
	}
	return out, nil
}

func envBool(env map[string]string, key string, def bool) (bool, error) {
	v, ok := env[key]
	if !ok || strings.TrimSpace(v) == "" {
		return def, nil
	}
	switch strings.ToLower(strings.TrimSpace(v)) {
	case "true", "1", "yes":
		return true, nil
	case "false", "0", "no":
		return false, nil
	default:
		return false, fmt.Errorf("%s: invalid boolean %q", key, v)
	}
}

func envInt(env map[string]string, key string, def int) (int, error) {
	v, ok := env[key]
	if !ok || strings.TrimSpace(v) == "" {
		return def, nil
	}
	n, err := strconv.Atoi(strings.TrimSpace(v))
	if err != nil {
		return 0, fmt.Errorf("%s: invalid integer %q", key, v)
	}
	return n, nil
}

func envSeconds(env map[string]string, key string, def int, allowZero bool) (time.Duration, error) {
	n, err := envInt(env, key, def)
	if err != nil {
		return 0, err
	}
	if n < 0 || (n == 0 && !allowZero) {
		return 0, fmt.Errorf("%s must be > 0", key)
	}
	return time.Duration(n) * time.Second, nil
}
