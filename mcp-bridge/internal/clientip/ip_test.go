package clientip

import (
	"net"
	"net/http"
	"testing"
)

func TestPrefix(t *testing.T) {
	if got := Prefix(net.ParseIP("203.0.113.55")); got != "203.0.113.0/24" {
		t.Fatal(got)
	}
	if got := Prefix(net.ParseIP("2001:db8:abcd:12::1")); got != "2001:db8:abcd::/48" {
		t.Fatal(got)
	}
	// IPv4-mapped IPv6 uses the v4 prefix.
	if got := Prefix(net.ParseIP("::ffff:203.0.113.9")); got != "203.0.113.0/24" {
		t.Fatal(got)
	}
}

func TestProxyHeaderTrust(t *testing.T) {
	_, trusted, err := net.ParseCIDR("172.16.0.0/12")
	if err != nil {
		t.Fatal(err)
	}
	nets := []*net.IPNet{trusted}
	req, _ := http.NewRequest(http.MethodPost, "http://bridge/mcp", nil)
	req.RemoteAddr = "172.18.0.5:43210"
	req.Header.Set("X-Real-IP", "203.0.113.9")
	if got := FromRequest(req, "X-Real-IP", nets).String(); got != "203.0.113.9" {
		t.Fatal(got)
	}
	req.RemoteAddr = "8.8.8.8:43210"
	req.Header.Set("X-Real-IP", "203.0.113.9")
	if got := FromRequest(req, "X-Real-IP", nets).String(); got != "8.8.8.8" {
		t.Fatalf("untrusted peer must ignore header, got %s", got)
	}
	req.RemoteAddr = "172.18.0.5:9"
	req.Header.Set("X-Real-IP", "not-an-ip")
	if got := FromRequest(req, "X-Real-IP", nets).String(); got != "172.18.0.5" {
		t.Fatal(got)
	}
}
