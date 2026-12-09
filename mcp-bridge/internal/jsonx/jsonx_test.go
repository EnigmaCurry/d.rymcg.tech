package jsonx

import (
	"errors"
	"strings"
	"testing"
)

func TestDuplicateKey(t *testing.T) {
	_, err := ParseObject([]byte(`{"a":1,"a":2}`), 64)
	if !errors.Is(err, ErrDuplicateKey) {
		t.Fatalf("got %v", err)
	}
}

func TestNestedDuplicateAllowed(t *testing.T) {
	obj, err := ParseObject([]byte(`{"a":{"b":1,"b":2}}`), 64)
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := obj["a"]; !ok {
		t.Fatal("missing a")
	}
}

func TestDepth(t *testing.T) {
	doc := `{"a":{"b":{"c":1}}}`
	if err := CheckDepth([]byte(doc), 2); !errors.Is(err, ErrDepth) {
		t.Fatalf("got %v", err)
	}
	if err := CheckDepth([]byte(doc), 3); err != nil {
		t.Fatal(err)
	}
	// braces inside strings do not count
	if d, err := Depth([]byte(`{"a":"{"}`)); err != nil || d != 1 {
		t.Fatalf("depth %d %v", d, err)
	}
}

func TestUTF8(t *testing.T) {
	_, err := ParseObject([]byte{'{', '"', 0xff, '"', ':', '1', '}'}, 64)
	if !errors.Is(err, ErrUTF8) {
		t.Fatalf("got %v", err)
	}
}

func TestArrayRejected(t *testing.T) {
	_, err := ParseObject([]byte(`[1,2]`), 64)
	if err == nil || !strings.Contains(err.Error(), "object") {
		t.Fatalf("got %v", err)
	}
}
