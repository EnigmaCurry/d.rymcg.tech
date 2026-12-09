// Package invite mints and verifies Ed25519 hosted-pool invites.
package invite

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"
)

const (
	alg = "Ed25519"
	typ = "mcp-bridge-invite"
	ver = 1
)

// Claims are the signed payload.
type Claims struct {
	JTI     string `json:"jti"`
	App     string `json:"app"`
	Profile string `json:"profile"`
	Budget  Budget `json:"budget"`
	IAT     int64  `json:"iat"`
	Exp     int64  `json:"exp"`
	Max     int    `json:"max"`
}

// Budget limits. A nil pointer means that dimension is unlimited.
type Budget struct {
	Tokens  *int `json:"tokens,omitempty"`
	Turns   *int `json:"turns,omitempty"`
	Minutes *int `json:"minutes,omitempty"`
}

type header struct {
	Alg string `json:"alg"`
	Typ string `json:"typ"`
	V   int    `json:"v"`
}

// GenerateKey returns an Ed25519 seed (32 bytes) and public key (32 bytes).
func GenerateKey() (seed, pub []byte, err error) {
	public, private, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return nil, nil, err
	}
	return private.Seed(), public, nil
}

// Mint signs claims. The private key is a 32-byte seed or a 64-byte ed25519 key.
func Mint(private []byte, c Claims) (string, error) {
	if c.App == "" || c.JTI == "" || c.Profile == "" || c.Exp == 0 {
		return "", errors.New("app, jti, profile, and exp are required")
	}
	if c.Max <= 0 {
		c.Max = 1
	}
	priv, err := privateKey(private)
	if err != nil {
		return "", err
	}
	hb, err := json.Marshal(header{Alg: alg, Typ: typ, V: ver})
	if err != nil {
		return "", err
	}
	pb, err := json.Marshal(c)
	if err != nil {
		return "", err
	}
	if len(pb) > 4096 {
		return "", errors.New("payload too large")
	}
	h64 := base64.RawURLEncoding.EncodeToString(hb)
	p64 := base64.RawURLEncoding.EncodeToString(pb)
	msg := h64 + "." + p64
	sig := ed25519.Sign(priv, []byte(msg))
	return msg + "." + base64.RawURLEncoding.EncodeToString(sig), nil
}

// Verify checks the signature and expiry. pub is the 32-byte public key.
func Verify(pub []byte, token string, now time.Time) (Claims, error) {
	var zero Claims
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return zero, errors.New("bad_invite")
	}
	hb, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil {
		return zero, errors.New("bad_invite")
	}
	pb, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return zero, errors.New("bad_invite")
	}
	sig, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil || len(sig) != ed25519.SignatureSize {
		return zero, errors.New("bad_invite")
	}
	if len(pb) > 4096 {
		return zero, errors.New("bad_invite")
	}
	var h header
	if err := json.Unmarshal(hb, &h); err != nil || h.Alg != alg || h.Typ != typ || h.V != ver {
		return zero, errors.New("bad_invite")
	}
	if len(pub) != ed25519.PublicKeySize || !ed25519.Verify(ed25519.PublicKey(pub), []byte(parts[0]+"."+parts[1]), sig) {
		return zero, errors.New("bad_invite")
	}
	var c Claims
	if err := json.Unmarshal(pb, &c); err != nil || c.JTI == "" || c.App == "" || c.Profile == "" {
		return zero, errors.New("bad_invite")
	}
	if c.Max <= 0 {
		c.Max = 1
	}
	if now.Unix() >= c.Exp {
		return zero, errors.New("expired")
	}
	return c, nil
}

func privateKey(b []byte) (ed25519.PrivateKey, error) {
	switch len(b) {
	case ed25519.SeedSize:
		return ed25519.NewKeyFromSeed(b), nil
	case ed25519.PrivateKeySize:
		return ed25519.PrivateKey(b), nil
	default:
		return nil, fmt.Errorf("private key must be %d or %d bytes", ed25519.SeedSize, ed25519.PrivateKeySize)
	}
}

// NewJTI is a 128-bit id, base64url without padding.
func NewJTI() (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(b[:]), nil
}
