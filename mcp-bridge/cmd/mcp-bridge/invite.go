package main

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"flag"
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/hosted"
	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/invite"
)

func main() {
	if len(os.Args) > 1 {
		switch os.Args[1] {
		case "healthcheck":
			os.Exit(runHealthcheck())
		case "keygen":
			os.Exit(runKeygen(os.Args[2:]))
		case "mint-invite":
			os.Exit(runMint(os.Args[2:]))
		case "revoke-invite":
			os.Exit(runRevoke(os.Args[2:]))
		case "hash-secret":
			os.Exit(runHash(os.Args[2:]))
		}
	}
	runServer()
}

func runKeygen(args []string) int {
	fs := flag.NewFlagSet("keygen", flag.ExitOnError)
	out := fs.String("out", "invite.key", "private seed file (mode 0600)")
	_ = fs.Parse(args)
	seed, pub, err := invite.GenerateKey()
	if err != nil {
		fmt.Fprintf(os.Stderr, "mcp-bridge: %s\n", err)
		return 1
	}
	if err := os.WriteFile(*out, seed, 0o600); err != nil {
		fmt.Fprintf(os.Stderr, "mcp-bridge: %s\n", err)
		return 1
	}
	fmt.Println(base64.RawURLEncoding.EncodeToString(pub))
	return 0
}

func runMint(args []string) int {
	fs := flag.NewFlagSet("mint-invite", flag.ExitOnError)
	keyPath := fs.String("key", "invite.key", "private seed file")
	app := fs.String("app", "", "page app id")
	profile := fs.String("profile", "default", "operator profile id")
	budget := fs.String("budget", "", "token budget, for example 50k")
	turns := fs.Int("turns", 0, "turn budget, 0 means unlimited")
	minutes := fs.Int("minutes", 0, "wall-clock minutes, 0 means unlimited")
	ttl := fs.String("ttl", "7d", "lifetime, for example 7d, 12h, 30m")
	redemptions := fs.Int("redemptions", 1, "distinct browser bindings")
	_ = fs.Parse(args)
	if *app == "" {
		fmt.Fprintln(os.Stderr, "mcp-bridge: -app is required")
		return 2
	}
	seed, err := os.ReadFile(*keyPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "mcp-bridge: %s\n", err)
		return 1
	}
	jti, err := invite.NewJTI()
	if err != nil {
		fmt.Fprintf(os.Stderr, "mcp-bridge: %s\n", err)
		return 1
	}
	now := time.Now().UTC()
	dur, err := parseTTL(*ttl)
	if err != nil {
		fmt.Fprintf(os.Stderr, "mcp-bridge: %s\n", err)
		return 2
	}
	claims := invite.Claims{
		JTI: jti, App: *app, Profile: *profile,
		IAT: now.Unix(), Exp: now.Add(dur).Unix(), Max: *redemptions,
	}
	if *budget != "" {
		n, err := parseBudget(*budget)
		if err != nil {
			fmt.Fprintf(os.Stderr, "mcp-bridge: %s\n", err)
			return 2
		}
		claims.Budget.Tokens = &n
	}
	if *turns > 0 {
		claims.Budget.Turns = turns
	}
	if *minutes > 0 {
		claims.Budget.Minutes = minutes
	}
	tok, err := invite.Mint(bytesTrim(seed), claims)
	if err != nil {
		fmt.Fprintf(os.Stderr, "mcp-bridge: %s\n", err)
		return 1
	}
	fmt.Println(tok)
	return 0
}

func runRevoke(args []string) int {
	fs := flag.NewFlagSet("revoke-invite", flag.ExitOnError)
	dbPath := fs.String("db", "", "SQLite ledger path")
	jti := fs.String("jti", "", "invite id")
	reason := fs.String("reason", "", "optional reason")
	_ = fs.Parse(args)
	if *dbPath == "" || *jti == "" {
		fmt.Fprintln(os.Stderr, "mcp-bridge: -db and -jti are required")
		return 2
	}
	db, err := hosted.Open(*dbPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "mcp-bridge: %s\n", err)
		return 1
	}
	defer db.Close()
	if err := db.Revoke(*jti, *reason, time.Now().UTC()); err != nil {
		fmt.Fprintf(os.Stderr, "mcp-bridge: %s\n", err)
		return 1
	}
	fmt.Println(*jti)
	return 0
}

func runHash(args []string) int {
	fs := flag.NewFlagSet("hash-secret", flag.ExitOnError)
	secret := fs.String("secret", "", "worker bearer secret")
	_ = fs.Parse(args)
	if *secret == "" {
		fmt.Fprintln(os.Stderr, "mcp-bridge: -secret is required")
		return 2
	}
	sum := sha256.Sum256([]byte(*secret))
	fmt.Println(hex.EncodeToString(sum[:]))
	return 0
}

func parseTTL(s string) (time.Duration, error) {
	s = strings.TrimSpace(s)
	if s == "" {
		return 0, fmt.Errorf("empty ttl")
	}
	unit := s[len(s)-1]
	num := s[:len(s)-1]
	n, err := strconv.Atoi(num)
	if err != nil {
		return time.ParseDuration(s)
	}
	switch unit {
	case 'd':
		return time.Duration(n) * 24 * time.Hour, nil
	case 'h':
		return time.Duration(n) * time.Hour, nil
	case 'm':
		return time.Duration(n) * time.Minute, nil
	default:
		return time.ParseDuration(s)
	}
}

func parseBudget(s string) (int, error) {
	s = strings.TrimSpace(strings.ToLower(s))
	mult := 1
	if strings.HasSuffix(s, "k") {
		mult = 1000
		s = strings.TrimSuffix(s, "k")
	} else if strings.HasSuffix(s, "m") {
		mult = 1000000
		s = strings.TrimSuffix(s, "m")
	}
	n, err := strconv.Atoi(s)
	if err != nil {
		return 0, fmt.Errorf("budget %q", s)
	}
	return n * mult, nil
}

func bytesTrim(b []byte) []byte {
	return []byte(strings.TrimSpace(string(b)))
}
