// Package jsonx parses JSON with a depth cap and rejects duplicate top-level keys.
package jsonx

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"unicode/utf8"
)

var (
	// ErrDuplicateKey is a duplicate top-level object key.
	ErrDuplicateKey = errors.New("duplicate key")
	// ErrDepth is a document nested deeper than the limit.
	ErrDepth = errors.New("json too deep")
	// ErrUTF8 is invalid UTF-8.
	ErrUTF8 = errors.New("invalid utf-8")
)

// ParseObject parses one JSON object. maxDepth counts nested objects and arrays.
func ParseObject(data []byte, maxDepth int) (map[string]json.RawMessage, error) {
	if !utf8.Valid(data) {
		return nil, ErrUTF8
	}
	if err := CheckDepth(data, maxDepth); err != nil {
		return nil, err
	}
	dec := json.NewDecoder(bytes.NewReader(bytes.TrimSpace(data)))
	dec.UseNumber()
	tok, err := dec.Token()
	if err != nil {
		return nil, err
	}
	if d, ok := tok.(json.Delim); !ok || d != '{' {
		return nil, errors.New("expected object")
	}
	out := map[string]json.RawMessage{}
	for dec.More() {
		tok, err = dec.Token()
		if err != nil {
			return nil, err
		}
		key, ok := tok.(string)
		if !ok {
			return nil, errors.New("expected string key")
		}
		if _, exists := out[key]; exists {
			return nil, ErrDuplicateKey
		}
		var raw json.RawMessage
		if err := dec.Decode(&raw); err != nil {
			return nil, err
		}
		out[key] = raw
	}
	tok, err = dec.Token()
	if err != nil {
		return nil, err
	}
	if d, ok := tok.(json.Delim); !ok || d != '}' {
		return nil, errors.New("expected end of object")
	}
	var extra json.RawMessage
	if err := dec.Decode(&extra); err != io.EOF {
		return nil, errors.New("trailing data")
	}
	return out, nil
}

// CheckDepth returns ErrDepth when nesting exceeds maxDepth.
func CheckDepth(data []byte, maxDepth int) error {
	depth, err := Depth(data)
	if err != nil {
		return err
	}
	if depth > maxDepth {
		return fmt.Errorf("%w: %d", ErrDepth, depth)
	}
	return nil
}

// Depth returns the maximum object/array nesting, ignoring braces inside strings.
func Depth(data []byte) (int, error) {
	depth := 0
	max := 0
	inStr := false
	esc := false
	for _, c := range data {
		if inStr {
			if esc {
				esc = false
				continue
			}
			if c == '\\' {
				esc = true
				continue
			}
			if c == '"' {
				inStr = false
			}
			continue
		}
		switch c {
		case '"':
			inStr = true
		case '{', '[':
			depth++
			if depth > max {
				max = depth
			}
		case '}', ']':
			depth--
			if depth < 0 {
				return 0, errors.New("invalid json")
			}
		}
	}
	return max, nil
}

// Encode marshals v as compact JSON without HTML escaping.
func Encode(v any) ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return nil, err
	}
	return bytes.TrimRight(buf.Bytes(), "\n"), nil
}
