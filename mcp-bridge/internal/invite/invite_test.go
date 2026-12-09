package invite

import (
	"bytes"
	"testing"
	"time"
)

func TestMintVerify(t *testing.T) {
	seed, pub, err := GenerateKey()
	if err != nil {
		t.Fatal(err)
	}
	n := 50000
	turns := 4
	c := Claims{
		JTI: "jti-test-value", App: "synth", Profile: "default",
		Budget: Budget{Tokens: &n, Turns: &turns},
		IAT:    time.Now().Unix(), Exp: time.Now().Add(time.Hour).Unix(), Max: 1,
	}
	tok, err := Mint(seed, c)
	if err != nil {
		t.Fatal(err)
	}
	got, err := Verify(pub, tok, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if got.App != "synth" || got.Budget.Tokens == nil || *got.Budget.Tokens != 50000 {
		t.Fatalf("%+v", got)
	}
	if _, err := Verify(pub, tok, time.Now().Add(2*time.Hour)); err == nil || err.Error() != "expired" {
		t.Fatal(err)
	}
	bad := []byte(tok)
	if i := bytes.LastIndexByte(bad, '.'); i > 0 && i+2 < len(bad) {
		bad[i+2] ^= 0x1
	}
	if _, err := Verify(pub, string(bad), time.Now()); err == nil {
		t.Fatal("tampered token")
	}
}
