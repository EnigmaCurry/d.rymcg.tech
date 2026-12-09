package sessions

import (
	"crypto/sha256"
	"encoding/hex"
	"io"
	"strings"
	"unicode/utf8"
)

// Agent is the fingerprint material of one MCP client.
type Agent struct {
	IPPrefix      string
	UserAgent     string
	ClientName    string
	ClientVersion string
	FP            [32]byte
}

// NewAgent normalizes the inputs and computes the fingerprint.
func NewAgent(ipPrefix, ua, name, version string) Agent {
	ua = trunc(strings.TrimSpace(ua), 128)
	name = strings.ToLower(trunc(strings.TrimSpace(name), 64))
	version = trunc(strings.TrimSpace(version), 64)
	return Agent{
		IPPrefix:      ipPrefix,
		UserAgent:     ua,
		ClientName:    name,
		ClientVersion: version,
		FP:            fingerprint(ipPrefix, ua, name),
	}
}

// FP8 is the first 8 hex chars of the fingerprint, safe to log.
func (a Agent) FP8() string {
	return hex.EncodeToString(a.FP[:])[:8]
}

// sameAgent matches an exact fingerprint. A follow-up request that omits
// client_name still matches when the IP prefix and User-Agent are the same.
func sameAgent(stored, incoming Agent) bool {
	if stored.FP == incoming.FP {
		return true
	}
	return incoming.ClientName == "" && stored.IPPrefix != "" &&
		incoming.IPPrefix == stored.IPPrefix && incoming.UserAgent == stored.UserAgent
}

func fingerprint(ipPrefix, ua, name string) [32]byte {
	h := sha256.New()
	_, _ = io.WriteString(h, ipPrefix)
	_, _ = h.Write([]byte{'\n'})
	_, _ = io.WriteString(h, ua)
	_, _ = h.Write([]byte{'\n'})
	_, _ = io.WriteString(h, name)
	var out [32]byte
	copy(out[:], h.Sum(nil))
	return out
}

func trunc(s string, max int) string {
	if len(s) <= max {
		return s
	}
	for max > 0 && !utf8.RuneStart(s[max]) {
		max--
	}
	return s[:max]
}
