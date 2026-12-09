package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	_ "time/tzdata"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/bridge"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/config"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/log"
)

func runHealthcheck() int {
	listen := ":8080"
	if cfg, err := config.Load(os.Environ()); err == nil && cfg.Listen != "" {
		listen = cfg.Listen
	}
	return bridge.Healthcheck(listen)
}

func runServer() {
	cfg, err := config.Load(os.Environ())
	if err != nil {
		fmt.Fprintf(os.Stderr, "mcp-bridge: %s\n", err)
		os.Exit(2)
	}
	logger := log.New(os.Stdout, cfg.LogLevel)
	srv, err := bridge.New(cfg, logger)
	if err != nil {
		fmt.Fprintf(os.Stderr, "mcp-bridge: %s\n", err)
		os.Exit(2)
	}
	logger.Info("bridge.started", map[string]any{"listen": cfg.Listen})
	httpSrv := &http.Server{
		Addr:              cfg.Listen,
		Handler:           srv,
		ReadHeaderTimeout: 10 * time.Second,
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	srv.StartSweeper(ctx, time.Second)
	go func() {
		<-ctx.Done()
		srv.Shutdown()
		shut, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = httpSrv.Shutdown(shut)
	}()
	if err := httpSrv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		fmt.Fprintf(os.Stderr, "mcp-bridge: %s\n", err)
		os.Exit(1)
	}
}
