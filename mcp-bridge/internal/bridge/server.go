// Package bridge wires the page socket and the MCP endpoint into one server.
package bridge

import (
	"context"
	"net"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/config"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/hosted"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/httpx"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/log"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/mcp"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/sessions"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/ws"
)

// Server is the mcp-bridge HTTP server.
type Server struct {
	cfg    *config.Config
	log    *log.Logger
	store  *sessions.Store
	page   *ws.Handler
	worker *ws.WorkerHandler
	agent  *mcp.Handler
	pool   *hosted.Pool
	demo   http.Handler
}

// New builds a server. The sweeper is not started.
func New(cfg *config.Config, logger *log.Logger) (*Server, error) {
	store := sessions.NewStore(cfg, logger)
	var pool *hosted.Pool
	if cfg.HostedPool {
		db, err := hosted.Open(cfg.HostedDB)
		if err != nil {
			return nil, err
		}
		pool = hosted.NewPool(cfg, logger, store, db)
	}
	s := &Server{
		cfg:    cfg,
		log:    logger,
		store:  store,
		pool:   pool,
		page:   &ws.Handler{Cfg: cfg, Log: logger, Store: store, Pool: pool},
		worker: &ws.WorkerHandler{Cfg: cfg, Log: logger, Pool: pool},
		agent:  mcp.NewHandler(cfg, logger, store),
	}
	if cfg.Dev {
		if st, err := os.Stat("demo"); err == nil && st.IsDir() {
			s.demo = http.StripPrefix("/demo/", http.FileServer(http.Dir("demo")))
		}
	}
	return s, nil
}

// Store is the in-memory session table.
func (s *Server) Store() *sessions.Store { return s.store }

// StartSweeper expires sessions until ctx is cancelled.
func (s *Server) StartSweeper(ctx context.Context, every time.Duration) {
	if every <= 0 {
		every = time.Second
	}
	t := time.NewTicker(every)
	go func() {
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				s.store.Sweep()
				if s.pool != nil {
					s.pool.Tick()
				}
			}
		}
	}()
}

// Shutdown drops every session.
func (s *Server) Shutdown() { s.store.Shutdown() }

// ServeHTTP routes health, page, and MCP requests.
func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	switch {
	case r.URL.Path == "/healthz":
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			w.Header().Set("Allow", "GET")
			httpx.Write(w, http.StatusMethodNotAllowed, map[string]string{"error": "method_not_allowed"})
			return
		}
		httpx.Write(w, http.StatusOK, map[string]string{"status": "ok"})
	case r.URL.Path == "/page":
		s.page.ServeHTTP(w, r)
	case r.URL.Path == "/worker":
		s.worker.ServeHTTP(w, r)
	case r.URL.Path == "/mcp" || strings.HasPrefix(r.URL.Path, "/mcp/"):
		s.agent.ServeHTTP(w, r)
	case s.demo != nil && (r.URL.Path == "/demo" || strings.HasPrefix(r.URL.Path, "/demo/")):
		if r.URL.Path == "/demo" {
			http.Redirect(w, r, "/demo/", http.StatusFound)
			return
		}
		s.demo.ServeHTTP(w, r)
	default:
		httpx.NotFound(w)
	}
}

// Healthcheck GETs /healthz on the listen address and returns a process status.
func Healthcheck(listen string) int {
	client := http.Client{Timeout: 2 * time.Second}
	resp, err := client.Get(healthURL(listen))
	if err != nil {
		return 1
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return 1
	}
	return 0
}

func healthURL(listen string) string {
	host, port, err := net.SplitHostPort(listen)
	if err != nil {
		return "http://127.0.0.1:8080/healthz"
	}
	if host == "" || host == "0.0.0.0" || host == "::" {
		host = "127.0.0.1"
	}
	return "http://" + net.JoinHostPort(host, port) + "/healthz"
}
