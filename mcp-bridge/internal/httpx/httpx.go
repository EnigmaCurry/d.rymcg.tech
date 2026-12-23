// Package httpx writes the small JSON responses shared by the bridge endpoints.
package httpx

import (
	"net/http"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/jsonx"
)

// Security sets the headers required on every agent and page HTTP response.
func Security(w http.ResponseWriter) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("X-Content-Type-Options", "nosniff")
}

// Write sends one JSON document with the security headers.
func Write(w http.ResponseWriter, status int, v any) {
	Security(w)
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	b, err := jsonx.Encode(v)
	if err != nil {
		return
	}
	_, _ = w.Write(b)
}

// NotFound is the uniform unknown-token body.
func NotFound(w http.ResponseWriter) {
	Security(w)
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusNotFound)
	_, _ = w.Write([]byte(`{"error":"not_found"}`))
}
