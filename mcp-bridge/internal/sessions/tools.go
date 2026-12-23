package sessions

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"regexp"
	"unicode/utf8"

	"github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/jsonx"
)

var toolNameRe = regexp.MustCompile(`^[a-zA-Z0-9_.-]{1,64}$`)

// Annotations are the WebMCP hints the bridge keeps.
type Annotations struct {
	ReadOnlyHint         *bool `json:"readOnlyHint,omitempty"`
	UntrustedContentHint *bool `json:"untrustedContentHint,omitempty"`
	ConsequentialHint    *bool `json:"consequentialHint,omitempty"`
}

// Tool is a validated tool descriptor.
type Tool struct {
	Name        string          `json:"name"`
	Title       string          `json:"title,omitempty"`
	Description string          `json:"description"`
	InputSchema json.RawMessage `json:"inputSchema"`
	Annotations *Annotations    `json:"annotations,omitempty"`
}

// ValidateTools checks a tools.set list. Any invalid tool rejects the whole list.
func ValidateTools(raws []json.RawMessage, maxTools, maxSchema, maxDepth int) ([]Tool, error) {
	if len(raws) > maxTools {
		return nil, fmt.Errorf("too many tools")
	}
	out := make([]Tool, 0, len(raws))
	seen := map[string]bool{}
	for i, raw := range raws {
		tool, err := validateTool(raw, maxSchema, maxDepth)
		if err != nil {
			return nil, fmt.Errorf("tool %d: %w", i, err)
		}
		if seen[tool.Name] {
			return nil, fmt.Errorf("tool %d: duplicate name %s", i, tool.Name)
		}
		seen[tool.Name] = true
		out = append(out, tool)
	}
	return out, nil
}

func validateTool(raw json.RawMessage, maxSchema, maxDepth int) (Tool, error) {
	var in struct {
		Name        string          `json:"name"`
		Title       string          `json:"title"`
		Description string          `json:"description"`
		InputSchema json.RawMessage `json:"inputSchema"`
		Annotations json.RawMessage `json:"annotations"`
	}
	if err := json.Unmarshal(raw, &in); err != nil {
		return Tool{}, fmt.Errorf("not an object")
	}
	if !toolNameRe.MatchString(in.Name) {
		return Tool{}, fmt.Errorf("invalid name")
	}
	if n := utf8.RuneCountInString(in.Title); n > 128 {
		return Tool{}, fmt.Errorf("title too long")
	}
	if n := utf8.RuneCountInString(in.Description); n < 1 || n > 1024 {
		return Tool{}, fmt.Errorf("description must be 1-1024 characters")
	}
	if len(in.InputSchema) == 0 || len(in.InputSchema) > maxSchema {
		return Tool{}, fmt.Errorf("inputSchema size")
	}
	if err := jsonx.CheckDepth(in.InputSchema, maxDepth); err != nil {
		return Tool{}, fmt.Errorf("inputSchema depth")
	}
	var schema map[string]any
	if err := json.Unmarshal(in.InputSchema, &schema); err != nil {
		return Tool{}, fmt.Errorf("inputSchema")
	}
	typ, _ := schema["type"].(string)
	if typ != "object" {
		return Tool{}, fmt.Errorf("inputSchema type must be object")
	}
	norm, err := json.Marshal(schema)
	if err != nil {
		return Tool{}, err
	}
	ann, err := filterAnnotations(in.Annotations)
	if err != nil {
		return Tool{}, err
	}
	return Tool{
		Name:        in.Name,
		Title:       in.Title,
		Description: in.Description,
		InputSchema: norm,
		Annotations: ann,
	}, nil
}

func filterAnnotations(raw json.RawMessage) (*Annotations, error) {
	if len(raw) == 0 || string(raw) == "null" {
		return nil, nil
	}
	var m map[string]json.RawMessage
	if err := json.Unmarshal(raw, &m); err != nil {
		return nil, fmt.Errorf("annotations")
	}
	ann := &Annotations{}
	var set bool
	for _, key := range []string{"readOnlyHint", "untrustedContentHint", "consequentialHint"} {
		raw, ok := m[key]
		if !ok {
			continue
		}
		var b bool
		if err := json.Unmarshal(raw, &b); err != nil {
			return nil, fmt.Errorf("annotation %s", key)
		}
		set = true
		switch key {
		case "readOnlyHint":
			ann.ReadOnlyHint = &b
		case "untrustedContentHint":
			ann.UntrustedContentHint = &b
		case "consequentialHint":
			ann.ConsequentialHint = &b
		}
	}
	if !set {
		return nil, nil
	}
	return ann, nil
}

func hashTools(tools []Tool) string {
	b, _ := jsonx.Encode(tools)
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}
