package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/plugins/harness/pi"
)

type sessionStore struct {
	mu    sync.Mutex
	state json.RawMessage
}

func (s *sessionStore) Read() json.RawMessage {
	s.mu.Lock()
	defer s.mu.Unlock()
	return bytes.Clone(s.state)
}

func (s *sessionStore) Commit(_ context.Context, data json.RawMessage) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.state = bytes.Clone(data)
	return nil
}

func check(err error) {
	if err != nil {
		panic(err)
	}
}
func encode(value any) json.RawMessage {
	data, err := json.Marshal(value)
	check(err)
	return data
}

func nativeReplay(executable string) {
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	directory, err := os.MkdirTemp("", "chief-pi-replay-")
	check(err)
	defer os.RemoveAll(directory)
	root, err := filepath.EvalSymlinks(directory)
	check(err)
	agent := filepath.Join(root, "agent")
	destination := filepath.Join(root, "destination")
	check(os.Mkdir(agent, 0700))
	check(os.Mkdir(destination, 0700))

	requests := make(chan []byte, 4)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, err := io.ReadAll(r.Body)
		check(err)
		requests <- body
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, "data: {\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"fixture reply\"},\"finish_reason\":null}]}\n\ndata: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n")
	}))
	defer server.Close()
	config := map[string]any{"id": "good", "reasoning": false, "input": []string{"text"}, "contextWindow": 8192, "maxTokens": 512}
	provider := map[string]any{"baseUrl": server.URL + "/v1", "api": "openai-completions", "apiKey": "fixture", "models": []any{config}}
	check(os.WriteFile(filepath.Join(agent, "models.json"), encode(map[string]any{"providers": map[string]any{"fixture": provider}}), 0600))
	check(os.WriteFile(filepath.Join(agent, "settings.json"), []byte(`{"defaultProvider":"fixture","defaultModel":"good","defaultThinkingLevel":"off"}`), 0600))
	host := plugin.HostContext{HarnessDataRoot: filepath.Join(root, "threads"), ResolveExecutable: func(context.Context, string, string, string) (string, error) { return executable, nil }, Environment: func(context.Context) (map[string]string, error) {
		return map[string]string{"HOME": root, "PATH": os.Getenv("PATH"), "PI_CODING_AGENT_DIR": agent, "PI_OFFLINE": "1"}, nil
	}}
	adapter := pi.New(host)
	defer adapter.Close()
	settings := pi.ThreadSettings{Provider: "removed-provider", Model: "removed-model", ThinkingLevel: "off"}
	menu, err := adapter.Settings().Presentation(ctx, plugin.SettingsPresentationRequest{Cwd: destination, ThreadSettings: encode(settings)})
	check(err)
	var catalog struct {
		CLI    struct{ Status string }
		Models []pi.Model
	}
	check(json.Unmarshal(menu, &catalog))
	found := false
	for _, m := range catalog.Models {
		found = found || (m.Provider == "fixture" && m.ID == "good")
	}
	if catalog.CLI.Status != "ready" || !found {
		panic(fmt.Sprintf("editor could not list replacement model: %s", menu))
	}
	explicit := false
	availability, err := adapter.Probe(ctx, plugin.SettingsRequest{Cwd: destination, Settings: encode(pi.HarnessSettings{UseDefaultThreadSettings: &explicit, ThreadSettings: settings})}, "")
	check(err)
	if availability.Available {
		panic("probe silently accepted the removed provider")
	}
	fmt.Println("PASS saved provider disappeared: editor lists fixture/good, probe rejects removed selection")
	settings.Provider, settings.Model = "fixture", "good"
	for _, exists := range []bool{true, false} {
		source := filepath.Join(root, fmt.Sprintf("source-%t", exists))
		if exists {
			check(os.Mkdir(source, 0700))
		}
		const sourceID = "a2345678-1234-4567-8123-123456789012"
		header := encode(map[string]any{"type": "session", "version": 3, "id": sourceID, "timestamp": "2026-01-02T10:00:00.000Z", "cwd": source})
		snapshot := string(header) + "\n" + `{"type":"message","id":"7ad01234","parentId":null,"timestamp":"2026-01-02T10:00:01.000Z","message":{"role":"user","content":"history marker","timestamp":1767350001000}}` + "\n"
		snapshot += `{"type":"message","id":"70000002","parentId":"7ad01234","timestamp":"2026-01-02T10:00:02.000Z","message":{"role":"user","content":"unselected sibling","timestamp":1767350002000}}` + "\n"
		snapshot += `{"type":"message","id":"70000003","parentId":"7ad01234","timestamp":"2026-01-02T10:00:03.000Z","message":{"role":"user","content":"active branch","timestamp":1767350003000}}` + "\n"
		state := pi.State{Version: 1, NativeSessionJSONL: snapshot, Messages: []pi.MessageState{}, Executions: []model.PublicExecution{}}
		result, err := adapter.Fork(ctx, plugin.ForkRequest{Source: model.ThreadRecord{SessionRecord: model.SessionRecord{SessionState: encode(state)}}})
		check(err)
		store := &sessionStore{state: result.SessionState}
		tool := plugin.ToolBinding{Name: "fixture_only", Description: "Fixture", InputSchema: []byte(`{"type":"object","properties":{}}`),
			Execute: func(context.Context, plugin.ToolCall) (json.RawMessage, error) {
				return nil, fmt.Errorf("unexpected tool invocation")
			}}
		open := plugin.OpenContext{ThreadID: fmt.Sprintf("fork-%t", exists), SessionState: store, ReadThread: func() model.SessionRecord {
			return model.SessionRecord{Cwd: destination, Settings: encode(settings)}
		}, Injection: &plugin.Injection{Tools: &plugin.ToolInjection{Mode: "exclusive", Bindings: []plugin.ToolBinding{tool}}}}
		firstFile := ""
		for _, turn := range []string{"first", "resumed"} {
			handle, err := adapter.Open(ctx, open)
			check(err)
			func() {
				defer func() { check(handle.Close()) }()
				check(handle.Send(ctx, plugin.SendRequest{ExecutionID: turn, Input: model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: turn}}}}))
				for {
					check(json.Unmarshal(store.Read(), &state))
					latest := state.Executions[len(state.Executions)-1]
					if latest.Terminal() {
						if latest.Status != "completed" {
							panic(fmt.Sprintf("%s: %+v", turn, latest))
						}
						break
					}
					select {
					case <-ctx.Done():
						panic(ctx.Err())
					case <-time.After(20 * time.Millisecond):
					}
				}
			}()
			var body struct {
				Tools    []struct{ Function struct{ Name string } }
				Messages json.RawMessage
			}
			select {
			case raw := <-requests:
				check(json.Unmarshal(raw, &body))
			default:
				panic("model request missing")
			}
			if len(body.Tools) != 1 || body.Tools[0].Function.Name != tool.Name || !bytes.Contains(body.Messages, []byte("history marker")) || (turn == "resumed" && !bytes.Contains(body.Messages, []byte("fixture reply"))) {
				panic("unexpected tools or conversation in model request")
			}
			data, err := os.ReadFile(state.SessionFile)
			check(err)
			var persisted struct{ Cwd, ID string }
			first, _, _ := bytes.Cut(data, []byte{'\n'})
			check(json.Unmarshal(first, &persisted))
			if !bytes.Contains(data, []byte("active branch")) || bytes.Contains(data, []byte("unselected sibling")) {
				panic("native fork did not preserve the selected conversation branch")
			}
			if persisted.Cwd != destination || persisted.ID == sourceID || persisted.ID == "" || (firstFile != "" && state.SessionFile != firstFile) {
				panic(fmt.Sprintf("wrong native destination or session identity: %s %s", state.SessionFile, first))
			}
			firstFile = state.SessionFile
		}
		fmt.Printf("PASS source exists=%t: fork retained history, destination cwd, exclusive tool and native session across reopen\n", exists)
	}
}
