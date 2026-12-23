package sessions

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestValidateTools(t *testing.T) {
	ok := []json.RawMessage{toolRaw("set_background_color", "Set the page background color.")}
	tools, err := ValidateTools(ok, 64, 8192, 16)
	if err != nil || len(tools) != 1 || tools[0].InputSchema == nil {
		t.Fatal(err, tools)
	}
	dup := []json.RawMessage{toolRaw("echo", "One."), toolRaw("echo", "Two.")}
	if _, err := ValidateTools(dup, 64, 8192, 16); err == nil {
		t.Fatal("duplicate")
	}
	var bad json.RawMessage
	bad, _ = json.Marshal(map[string]any{
		"name":        "x",
		"description": "d",
		"inputSchema": map[string]any{"type": "string"},
	})
	if _, err := ValidateTools([]json.RawMessage{bad}, 64, 8192, 16); err == nil {
		t.Fatal("schema type")
	}
	nested := `{"type":"object"`
	for i := 0; i < 20; i++ {
		nested += `,"properties":{"a":{"type":"object"`
	}
	nested += strings.Repeat("}", 21)
	raw, _ := json.Marshal(map[string]any{
		"name": "x", "description": "d", "inputSchema": json.RawMessage(nested),
	})
	if _, err := ValidateTools([]json.RawMessage{raw}, 64, 8192, 16); err == nil {
		t.Fatal("expected depth error")
	}
	huge := strings.Repeat("a", 2000)
	raw, _ = json.Marshal(map[string]any{
		"name": "x", "description": huge, "inputSchema": map[string]any{"type": "object"},
	})
	if _, err := ValidateTools([]json.RawMessage{raw}, 64, 8192, 16); err == nil {
		t.Fatal("description length")
	}
	ann, _ := json.Marshal(map[string]any{
		"name": "x", "description": "d",
		"inputSchema": map[string]any{"type": "object"},
		"annotations": map[string]any{"readOnlyHint": true, "title": "nope", "consequentialHint": false},
		"exposedTo":   "model",
	})
	tools, err = ValidateTools([]json.RawMessage{ann}, 64, 8192, 16)
	if err != nil {
		t.Fatal(err)
	}
	if tools[0].Annotations == nil || tools[0].Annotations.ReadOnlyHint == nil || !*tools[0].Annotations.ReadOnlyHint {
		t.Fatal("annotation dropped")
	}
	if tools[0].Annotations.ConsequentialHint == nil || *tools[0].Annotations.ConsequentialHint {
		t.Fatal("false hint should be kept")
	}
	b, _ := json.Marshal(tools[0])
	if strings.Contains(string(b), "exposedTo") || strings.Contains(string(b), `"title":"nope"`) {
		t.Fatal(string(b))
	}
}
