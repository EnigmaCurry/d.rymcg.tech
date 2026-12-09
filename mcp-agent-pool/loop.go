package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/coder/websocket"
)

type profile struct {
	SystemPrompt   string   `json:"system_prompt"`
	Model          string   `json:"model"`
	MaxCallsPerTurn int     `json:"max_calls_per_turn"`
	DenyTools      []string `json:"deny_tools"`
}

type assign struct {
	JobID      string         `json:"job_id"`
	App        string         `json:"app"`
	Profile    string         `json:"profile"`
	AgentURL   string         `json:"agent_url"`
	AgentToken string         `json:"agent_token"`
	Budget     map[string]any `json:"budget"`
}

func dialWorker(ctx context.Context, cfg Config) error {
	conn, _, err := websocket.Dial(ctx, cfg.BridgeURL, &websocket.DialOptions{
		Subprotocols: []string{"bridge.v1"},
	})
	if err != nil {
		return err
	}
	defer conn.Close(websocket.StatusNormalClosure, "bye")
	if err := writeJSON(ctx, conn, map[string]string{"type": "worker.hello", "worker_id": cfg.WorkerID, "secret": cfg.Secret}); err != nil {
		return err
	}
	if _, err := readJSON(ctx, conn); err != nil {
		return err
	}
	if err := writeJSON(ctx, conn, map[string]string{"type": "worker.ready"}); err != nil {
		return err
	}
	userCh := make(chan string, 4)
	var current context.CancelFunc
	for {
		msg, err := readJSON(ctx, conn)
		if err != nil {
			return err
		}
		switch msg["type"] {
		case "job.assign":
			var job assign
			b, _ := json.Marshal(msg)
			if json.Unmarshal(b, &job) != nil {
				continue
			}
			if current != nil {
				current()
			}
			jobCtx, cancel := context.WithCancel(ctx)
			current = cancel
			go runJob(jobCtx, conn, cfg, job, userCh)
		case "chat.user":
			if text, _ := msg["text"].(string); text != "" {
				select {
				case userCh <- text:
				default:
				}
			}
		case "job.stop":
			if current != nil {
				current()
			}
		}
	}
}

func runJob(ctx context.Context, conn *websocket.Conn, cfg Config, job assign, userCh <-chan string) {
	prof, ok := cfg.Profiles[job.Profile]
	if !ok {
		prof, ok = cfg.Profiles["default"]
	}
	if !ok {
		_ = writeJSON(ctx, conn, map[string]any{"type": "job.done", "job_id": job.JobID, "ok": false})
		return
	}
	if prof.Model == "" {
		prof.Model = cfg.Model
	}
	if prof.MaxCallsPerTurn <= 0 {
		prof.MaxCallsPerTurn = 4
	}
	tools, err := mcpTools(ctx, job.AgentURL)
	if err != nil {
		_ = writeJSON(ctx, conn, map[string]any{"type": "job.done", "job_id": job.JobID, "ok": false})
		return
	}
	tools = filterTools(tools, prof.DenyTools)
	msgs := []map[string]any{{"role": "system", "content": prof.SystemPrompt}}
	pending := ""
	calls := 0
	for {
		select {
		case <-ctx.Done():
			return
		case text := <-userCh:
			pending = text
		default:
		}
		if pending == "" && len(msgs) == 1 {
			select {
			case <-ctx.Done():
				return
			case text := <-userCh:
				pending = text
			case <-time.After(30 * time.Second):
				_ = writeJSON(ctx, conn, map[string]any{"type": "job.done", "job_id": job.JobID, "ok": false})
				return
			}
		}
		if pending != "" {
			msgs = append(msgs, map[string]any{"role": "user", "content": pending})
			pending = ""
		}
		reply, tokens, err := complete(ctx, cfg, prof, msgs, tools)
		if err != nil {
			_ = writeJSON(ctx, conn, map[string]any{"type": "job.done", "job_id": job.JobID, "ok": false})
			return
		}
		_ = writeJSON(ctx, conn, map[string]any{"type": "job.usage", "job_id": job.JobID, "tokens": tokens, "turns": 1})
		if len(reply.ToolCalls) > 0 && calls < prof.MaxCallsPerTurn {
			calls++
			msgs = append(msgs, map[string]any{"role": "assistant", "tool_calls": reply.ToolCalls})
			for _, call := range reply.ToolCalls {
				out, _ := mcpCall(ctx, job.AgentURL, call.Function.Name, call.Function.Arguments)
				msgs = append(msgs, map[string]any{"role": "tool", "tool_call_id": call.ID, "content": out})
			}
			continue
		}
		_ = writeJSON(ctx, conn, map[string]any{
			"type": "chat.agent", "job_id": job.JobID, "id": "a-" + job.JobID, "seq": 1, "text": reply.Content, "done": true,
		})
		_ = writeJSON(ctx, conn, map[string]any{"type": "job.done", "job_id": job.JobID, "ok": true})
		return
	}
}

type toolCall struct {
	ID       string `json:"id"`
	Type     string `json:"type"`
	Function struct {
		Name      string `json:"name"`
		Arguments string `json:"arguments"`
	} `json:"function"`
}

type completion struct {
	Content   string
	ToolCalls []toolCall
}

func complete(ctx context.Context, cfg Config, prof profile, msgs []map[string]any, tools []map[string]any) (completion, int, error) {
	body := map[string]any{"model": prof.Model, "messages": msgs}
	if len(tools) > 0 {
		body["tools"] = tools
	}
	raw, _ := json.Marshal(body)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, strings.TrimRight(cfg.ModelURL, "/")+"/chat/completions", bytes.NewReader(raw))
	if err != nil {
		return completion{}, 0, err
	}
	req.Header.Set("Content-Type", "application/json")
	if cfg.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+cfg.APIKey)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return completion{}, 0, err
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	if resp.StatusCode >= 300 {
		return completion{}, 0, fmt.Errorf("model status %d", resp.StatusCode)
	}
	var parsed struct {
		Choices []struct {
			Message struct {
				Content   string     `json:"content"`
				ToolCalls []toolCall `json:"tool_calls"`
			} `json:"message"`
		} `json:"choices"`
		Usage struct {
			TotalTokens int `json:"total_tokens"`
		} `json:"usage"`
	}
	if err := json.Unmarshal(b, &parsed); err != nil {
		return completion{}, 0, err
	}
	if len(parsed.Choices) == 0 {
		return completion{}, parsed.Usage.TotalTokens, nil
	}
	tokens := parsed.Usage.TotalTokens
	if tokens == 0 {
		tokens = 1
	}
	return completion{Content: parsed.Choices[0].Message.Content, ToolCalls: parsed.Choices[0].Message.ToolCalls}, tokens, nil
}

func mcpTools(ctx context.Context, agentURL string) ([]map[string]any, error) {
	if _, err := mcpPost(ctx, agentURL, map[string]any{
		"jsonrpc": "2.0", "id": 1, "method": "initialize",
		"params": map[string]any{"protocolVersion": "2025-11-25", "capabilities": map[string]any{}, "clientInfo": map[string]any{"name": "mcp-agent-pool", "version": "0.1.0"}},
	}); err != nil {
		return nil, err
	}
	out, err := mcpPost(ctx, agentURL, map[string]any{"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
	if err != nil {
		return nil, err
	}
	var parsed struct {
		Result struct {
			Tools []struct {
				Name        string         `json:"name"`
				Description string         `json:"description"`
				InputSchema map[string]any `json:"inputSchema"`
			} `json:"tools"`
		} `json:"result"`
	}
	if err := json.Unmarshal(out, &parsed); err != nil {
		return nil, err
	}
	var tools []map[string]any
	for _, tool := range parsed.Result.Tools {
		schema := tool.InputSchema
		if schema == nil {
			schema = map[string]any{"type": "object"}
		}
		tools = append(tools, map[string]any{
			"type": "function",
			"function": map[string]any{
				"name": tool.Name, "description": tool.Description, "parameters": schema,
			},
		})
	}
	return tools, nil
}

func mcpCall(ctx context.Context, agentURL, name, args string) (string, error) {
	var parsed any
	if json.Unmarshal([]byte(args), &parsed) != nil || parsed == nil {
		parsed = map[string]any{}
	}
	out, err := mcpPost(ctx, agentURL, map[string]any{
		"jsonrpc": "2.0", "id": name, "method": "tools/call",
		"params": map[string]any{"name": name, "arguments": parsed},
	})
	if err != nil {
		return "", err
	}
	return string(out), nil
}

func mcpPost(ctx context.Context, agentURL string, body any) ([]byte, error) {
	raw, _ := json.Marshal(body)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, agentURL, bytes.NewReader(raw))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	if resp.StatusCode >= 300 {
		return b, fmt.Errorf("mcp status %d", resp.StatusCode)
	}
	return b, nil
}

func filterTools(tools []map[string]any, deny []string) []map[string]any {
	if len(deny) == 0 {
		return tools
	}
	skip := map[string]bool{}
	for _, name := range deny {
		skip[name] = true
	}
	var out []map[string]any
	for _, tool := range tools {
		fn, _ := tool["function"].(map[string]any)
		name, _ := fn["name"].(string)
		if !skip[name] {
			out = append(out, tool)
		}
	}
	return out
}

func writeJSON(ctx context.Context, conn *websocket.Conn, v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return conn.Write(ctx, websocket.MessageText, b)
}

func readJSON(ctx context.Context, conn *websocket.Conn) (map[string]any, error) {
	_, b, err := conn.Read(ctx)
	if err != nil {
		return nil, err
	}
	var m map[string]any
	if err := json.Unmarshal(b, &m); err != nil {
		return nil, err
	}
	return m, nil
}
