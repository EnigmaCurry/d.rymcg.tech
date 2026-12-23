package sessions

import (
	"encoding/json"
	"strings"
)

// User-facing tool results. Wording matches SPEC.md section 9.5.
const (
	MsgPageDown        = "The page is not open. Ask the user to reopen or reconnect the page."
	MsgCallTimeout     = "The page did not answer in time."
	MsgAwaiting        = "Waiting for the user to approve this agent in the web page. Ask the user to click Allow, then retry."
	MsgDenied          = "The user denied this agent."
	MsgApprovalTimeout = "Approval in the page timed out."
	MsgEnded           = "The session has ended."
	MsgTooMany         = "Too many concurrent calls"
	MsgBadResult       = "Page returned an invalid result"
	MsgCancelled       = "The call was cancelled."
)

// TextPart is one text content block.
type TextPart struct {
	Type string `json:"type"`
	Text string `json:"text"`
}

// TextResult is a tools/call result.
type TextResult struct {
	Content []TextPart `json:"content"`
	IsError bool       `json:"isError"`
}

// ToolError builds an isError result.
func ToolError(text string) TextResult {
	return TextResult{Content: []TextPart{{Type: "text", Text: text}}, IsError: true}
}

// ProtocolError is a JSON-RPC failure, not a tool result.
type ProtocolError struct {
	Code    int
	Message string
}

func (e *ProtocolError) Error() string { return e.Message }

func parsePageResult(raw json.RawMessage, max int) (TextResult, bool) {
	if len(raw) == 0 || len(raw) > max {
		return TextResult{}, false
	}
	var body struct {
		Content []struct {
			Type string `json:"type"`
			Text string `json:"text"`
		} `json:"content"`
		IsError bool `json:"isError"`
	}
	if err := json.Unmarshal(raw, &body); err != nil || body.Content == nil {
		return TextResult{}, false
	}
	out := TextResult{Content: make([]TextPart, 0, len(body.Content)), IsError: body.IsError}
	for _, c := range body.Content {
		if c.Type != "text" {
			return TextResult{}, false
		}
		out.Content = append(out.Content, TextPart{Type: "text", Text: stripControls(c.Text)})
	}
	b, err := json.Marshal(out)
	if err != nil || len(b) > max {
		return TextResult{}, false
	}
	return out, true
}

func stripControls(s string) string {
	return strings.Map(func(r rune) rune {
		if r < 0x20 && r != '\n' && r != '\t' {
			return -1
		}
		return r
	}, s)
}
