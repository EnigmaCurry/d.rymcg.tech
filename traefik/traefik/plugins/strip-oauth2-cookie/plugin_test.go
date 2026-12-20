package stripoauth2cookie

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestStripRequestCookies(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name       string
		cookieName string
		headers    []string
		wantCookie string
		wantHeader bool
	}{
		{
			name:       "single oauth2 cookie",
			cookieName: "_oauth2_proxy",
			headers:    []string{"_oauth2_proxy=session"},
			wantHeader: false,
		},
		{
			name:       "multiple cookies keep the app cookie",
			cookieName: "_oauth2_proxy",
			headers:    []string{"app=keep; _oauth2_proxy=session; theme=dark"},
			wantCookie: "app=keep; theme=dark",
			wantHeader: true,
		},
		{
			name:       "split and csrf cookies",
			cookieName: "_oauth2_proxy",
			headers:    []string{"_oauth2_proxy_0=aaa; app=keep; _oauth2_proxy_1=bbb; _oauth2_proxy_csrf=ccc"},
			wantCookie: "app=keep",
			wantHeader: true,
		},
		{
			name:       "no cookie header",
			cookieName: "_oauth2_proxy",
			headers:    nil,
			wantHeader: false,
		},
		{
			name:       "only oauth2 cookie",
			cookieName: "_oauth2_proxy",
			headers:    []string{"_oauth2_proxy=session"},
			wantHeader: false,
		},
		{
			name:       "similar name is preserved",
			cookieName: "_oauth2_proxy",
			headers:    []string{"my_oauth2_proxy=keep; _oauth2_proxy=session; _oauth2_proxyish=keep2"},
			wantCookie: "my_oauth2_proxy=keep; _oauth2_proxyish=keep2",
			wantHeader: true,
		},
		{
			name:       "whitespace around pairs",
			cookieName: "_oauth2_proxy",
			headers:    []string{"  app=keep ;  _oauth2_proxy=session ; theme=dark  "},
			wantCookie: "app=keep; theme=dark",
			wantHeader: true,
		},
		{
			name:       "multiple Cookie headers",
			cookieName: "_oauth2_proxy",
			headers:    []string{"app=keep; _oauth2_proxy=session", "_oauth2_proxy_0=aaa; theme=dark"},
			wantCookie: "app=keep; theme=dark",
			wantHeader: true,
		},
		{
			name:       "custom cookie name and prefix",
			cookieName: "sso_session",
			headers:    []string{"sso_session=abc; sso_session_0=def; sso_session_csrf=ghi; app=keep; _oauth2_proxy=other"},
			wantCookie: "app=keep; _oauth2_proxy=other",
			wantHeader: true,
		},
		{
			name:       "cookie value may contain equals",
			cookieName: "_oauth2_proxy",
			headers:    []string{"token=ab=cd; _oauth2_proxy=session"},
			wantCookie: "token=ab=cd",
			wantHeader: true,
		},
	}

	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			req := httptest.NewRequest(http.MethodGet, "https://app.example/", nil)
			for _, header := range tc.headers {
				req.Header.Add("Cookie", header)
			}

			stripRequestCookies(req, tc.cookieName)

			got := req.Header.Values("Cookie")
			if !tc.wantHeader {
				if len(got) != 0 {
					t.Fatalf("Cookie header still present: %q", got)
				}
				return
			}
			if len(got) != 1 {
				t.Fatalf("got %d Cookie headers, want 1: %q", len(got), got)
			}
			if got[0] != tc.wantCookie {
				t.Fatalf("Cookie = %q, want %q", got[0], tc.wantCookie)
			}
		})
	}
}

func TestServeHTTPForwardsRemainingCookies(t *testing.T) {
	t.Parallel()

	var seen string
	next := http.HandlerFunc(func(rw http.ResponseWriter, req *http.Request) {
		seen = req.Header.Get("Cookie")
		rw.WriteHeader(http.StatusNoContent)
	})

	handler, err := New(context.Background(), next, CreateConfig(), "strip")
	if err != nil {
		t.Fatal(err)
	}

	req := httptest.NewRequest(http.MethodGet, "https://app.example/", nil)
	req.Header.Set("Cookie", "app=keep; _oauth2_proxy=session; _oauth2_proxy_csrf=csrf")
	rr := httptest.NewRecorder()
	handler.ServeHTTP(rr, req)

	if rr.Code != http.StatusNoContent {
		t.Fatalf("status = %d, want %d", rr.Code, http.StatusNoContent)
	}
	if seen != "app=keep" {
		t.Fatalf("backend Cookie = %q, want %q", seen, "app=keep")
	}
}

func TestServeHTTPNoCookieHeader(t *testing.T) {
	t.Parallel()

	called := false
	next := http.HandlerFunc(func(rw http.ResponseWriter, req *http.Request) {
		called = true
		if _, ok := req.Header["Cookie"]; ok {
			t.Errorf("Cookie header was added: %q", req.Header.Values("Cookie"))
		}
		rw.WriteHeader(http.StatusNoContent)
	})

	handler, err := New(context.Background(), next, CreateConfig(), "strip")
	if err != nil {
		t.Fatal(err)
	}

	req := httptest.NewRequest(http.MethodGet, "https://app.example/", nil)
	rr := httptest.NewRecorder()
	handler.ServeHTTP(rr, req)
	if !called {
		t.Fatal("next handler was not called")
	}
}

func TestCustomCookieNameFromConfig(t *testing.T) {
	t.Parallel()

	var seen string
	next := http.HandlerFunc(func(rw http.ResponseWriter, req *http.Request) {
		seen = req.Header.Get("Cookie")
	})
	handler, err := New(context.Background(), next, &Config{CookieName: "sso"}, "strip")
	if err != nil {
		t.Fatal(err)
	}

	req := httptest.NewRequest(http.MethodGet, "https://app.example/", nil)
	req.Header.Set("Cookie", "sso=1; sso_0=2; _oauth2_proxy=keep")
	handler.ServeHTTP(httptest.NewRecorder(), req)
	if seen != "_oauth2_proxy=keep" {
		t.Fatalf("backend Cookie = %q, want %q", seen, "_oauth2_proxy=keep")
	}
}
