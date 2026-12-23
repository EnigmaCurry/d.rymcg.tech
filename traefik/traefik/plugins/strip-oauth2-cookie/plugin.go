// Package stripoauth2cookie removes the oauth2-proxy session cookie from
// requests after forward-auth has already validated it.
package stripoauth2cookie

import (
	"context"
	"net/http"
	"strings"
)

const defaultCookieName = "_oauth2_proxy"

// Config is the plugin configuration.
type Config struct {
	// CookieName is the oauth2-proxy session cookie name. The exact name and
	// every cookie whose name starts with CookieName+"_" are stripped.
	CookieName string `json:"cookieName,omitempty"`
}

// CreateConfig creates the default plugin configuration.
func CreateConfig() *Config {
	return &Config{
		CookieName: defaultCookieName,
	}
}

// StripOAuth2Cookie is the Traefik middleware.
type StripOAuth2Cookie struct {
	next       http.Handler
	cookieName string
	name       string
}

// New creates a new StripOAuth2Cookie plugin.
func New(ctx context.Context, next http.Handler, config *Config, name string) (http.Handler, error) {
	cookieName := defaultCookieName
	if config != nil && strings.TrimSpace(config.CookieName) != "" {
		cookieName = strings.TrimSpace(config.CookieName)
	}
	return &StripOAuth2Cookie{
		next:       next,
		cookieName: cookieName,
		name:       name,
	}, nil
}

func (s *StripOAuth2Cookie) ServeHTTP(rw http.ResponseWriter, req *http.Request) {
	stripRequestCookies(req, s.cookieName)
	s.next.ServeHTTP(rw, req)
}

// stripRequestCookies removes oauth2-proxy cookies from req. Other cookies
// keep their original spelling. A request with no Cookie header is left
// unchanged. If every cookie is stripped, the Cookie header is removed.
func stripRequestCookies(req *http.Request, cookieName string) {
	values := req.Header.Values("Cookie")
	if len(values) == 0 {
		return
	}

	kept := make([]string, 0)
	for _, header := range values {
		for _, part := range strings.Split(header, ";") {
			pair := strings.TrimSpace(part)
			if pair == "" {
				continue
			}
			if shouldStripCookie(cookieNameOf(pair), cookieName) {
				continue
			}
			kept = append(kept, pair)
		}
	}

	req.Header.Del("Cookie")
	if len(kept) > 0 {
		req.Header.Set("Cookie", strings.Join(kept, "; "))
	}
}

func cookieNameOf(pair string) string {
	name, _, found := strings.Cut(pair, "=")
	if !found {
		return strings.TrimSpace(pair)
	}
	return strings.TrimSpace(name)
}

func shouldStripCookie(name, cookieName string) bool {
	if name == cookieName {
		return true
	}
	return strings.HasPrefix(name, cookieName+"_")
}
