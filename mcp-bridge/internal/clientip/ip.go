// Package clientip resolves the client address and its fingerprint prefix.
package clientip

import (
	"net"
	"net/http"
	"strings"
)

// FromRequest returns the client IP. header is trusted only when the TCP peer
// is inside one of the trusted networks.
func FromRequest(r *http.Request, header string, trusted []*net.IPNet) net.IP {
	host := r.RemoteAddr
	if h, _, err := net.SplitHostPort(r.RemoteAddr); err == nil {
		host = h
	}
	peer := net.ParseIP(host)
	if peer != nil && header != "" && contains(peer, trusted) {
		raw := strings.TrimSpace(r.Header.Get(header))
		if i := strings.IndexByte(raw, ','); i >= 0 {
			raw = strings.TrimSpace(raw[:i])
		}
		if ip := net.ParseIP(raw); ip != nil {
			return ip
		}
	}
	return peer
}

func contains(ip net.IP, nets []*net.IPNet) bool {
	for _, n := range nets {
		if n.Contains(ip) {
			return true
		}
	}
	return false
}

// Prefix returns the IPv4 /24 or IPv6 /48 used in fingerprints and logs.
func Prefix(ip net.IP) string {
	if ip == nil {
		return ""
	}
	if v4 := ip.To4(); v4 != nil {
		return net.IPv4(v4[0], v4[1], v4[2], 0).String() + "/24"
	}
	v6 := ip.To16()
	if v6 == nil {
		return ""
	}
	masked := make(net.IP, 16)
	copy(masked[:6], v6[:6])
	return masked.String() + "/48"
}
