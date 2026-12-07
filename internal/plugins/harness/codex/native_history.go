package codex

import (
	"context"
	"encoding/json"
	"errors"
	"slices"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/plugin"
)

func (a *Adapter) NativeHistoryIdentities(state json.RawMessage) []string {
	var binding struct {
		ID string `json:"primarySessionId"`
	}
	_ = json.Unmarshal(state, &binding)
	return []string{binding.ID}
}

func (a *Adapter) SampleNativeTasks(ctx context.Context, req plugin.NativeHistoryRequest) ([]plugin.NativeTask, error) {
	settings := rawMap(req.Settings)
	configured := str(obj(settings["threadSettings"])["executablePath"])
	if configured == "" {
		configured = str(settings["executablePath"])
	}
	env, err := a.environment(ctx)
	if err != nil {
		return nil, err
	}
	target, err := ResolveExecutableTarget(ctx, req.Cwd, configured, env)
	if err != nil {
		return nil, err
	}
	server, err := StartAppServer(ctx, LaunchOptions{Executable: target.Executable, Cwd: req.Cwd, Environment: env,
		ConfigOverrides: []string{"features.plugins=false", "features.skills=false", "analytics.enabled=false"}})
	if err != nil {
		return nil, err
	}
	defer server.Close()
	sources := []string{"cli", "vscode", "exec", "appServer"}
	home := ceCodexHome(ceEnvironment(env))
	var tasks []plugin.NativeTask
	var partial error
	sessions := 0
	for _, archived := range []bool{false, true} {
		if sessions == plugin.NativeHistorySessions {
			break
		}
		list, err := server.Call(ctx, "thread/list", Map{"limit": plugin.NativeHistoryCandidates, "sortKey": "updated_at", "archived": archived, "sourceKinds": sources})
		if err != nil {
			partial = err
			continue
		}
		rows, ok := list["data"].([]any)
		if !ok {
			partial = errors.New("Codex did not return a native thread list")
			continue
		}
		for _, row := range rows[:min(len(rows), plugin.NativeHistoryCandidates)] {
			thread := obj(row)
			id, source := str(thread["id"]), str(thread["source"])
			parent := str(thread["forkedFromId"])
			origin := strings.ToLower(str(thread["originator"]))
			if id == "" || req.Owned(id) || (parent != "" && req.Owned(parent)) || !slices.Contains(sources, source) || strings.Contains(origin, "chief") ||
				strings.Contains(origin, "mokusei") || strings.Contains(origin, "openagent") || (source == "appServer" && origin == "") {
				continue
			}
			page, err := server.Call(ctx, "thread/turns/list", Map{"threadId": id, "itemsView": "full", "sortDirection": "desc", "limit": 8})
			if err != nil {
				partial = err
				continue
			}
			var uses map[string]plugin.NativeModelUse
			count := 0
			for _, row := range arr(page["data"]) {
				turn := obj(row)
				// The thread list describes the current configuration. Only a
				// recorded turn with an agent reply can attest a model choice.
				replied := slices.ContainsFunc(arr(turn["items"]), func(item any) bool {
					return obj(item)["type"] == "agentMessage"
				})
				for _, value := range arr(obj(row)["items"]) {
					item := obj(value)
					if item["type"] != "userMessage" {
						continue
					}
					if text := codexNativeUserTask(source, arr(item["content"])); text != "" {
						task := plugin.NativeTask{Text: text}
						if replied {
							if uses == nil {
								uses, err = codexTurnModels(ctx, home, str(thread["path"]), id, archived)
								if err != nil {
									partial = err
								}
							}
							task.NativeModelUse = uses[str(turn["id"])]
						}
						tasks = append(tasks, task)
						count++
					}
					if count == plugin.NativeHistoryTasksPerSession {
						break
					}
				}
				if count == plugin.NativeHistoryTasksPerSession {
					break
				}
			}
			if count != 0 {
				sessions++
				if sessions == plugin.NativeHistorySessions {
					break
				}
			}
		}
	}
	return tasks, partial
}

func codexNativeUserTask(source string, blocks []any) string {
	var texts []string
	for _, value := range blocks {
		block := obj(value)
		if block["type"] != "text" {
			continue
		}
		text := str(block["text"])
		if source != "vscode" {
			text = plugin.NativeTaskExcerpt(text)
		}
		if strings.TrimSpace(text) != "" {
			texts = append(texts, text)
		}
	}
	if source == "vscode" {
		// The formatter assembles the text in one block. Additional text
		// blocks have no reliable request boundary.
		if len(texts) != 1 {
			return ""
		}
		return plugin.NativeTaskExcerpt(codexEditorRequest(texts[0]))
	}
	return plugin.NativeTaskExcerpt(strings.Join(texts, "\n"))
}

const (
	codexIDEHeading           = "# Context from my IDE setup:"
	codexSelectionHeading     = "# Selected text:"
	codexRequestHeading       = "## My request:"
	codexLegacyRequestHeading = "## My request for Codex:"
)

// VS Code's formatter emits the automatic IDE context and any manual
// selections before one final request heading. Copied text can itself
// contain the heading, so use the last occurrence as the editor does.
func codexEditorRequest(text string) string {
	lines := strings.Split(strings.TrimSpace(strings.ReplaceAll(text, "\r\n", "\n")), "\n")
	wrapped := lines[0] == codexIDEHeading || lines[0] == codexSelectionHeading
	requestAt, selectionAt := -1, -1
	for i, line := range lines {
		if !wrapped && codexEditorMetadata(line) {
			return ""
		}
		if line == codexSelectionHeading {
			selectionAt = i
		}
		if codexEditorRequestLine(line) {
			requestAt = i
		}
	}
	if !wrapped {
		return text
	}
	if requestAt < 1 || (lines[requestAt] != codexRequestHeading && lines[requestAt] != codexLegacyRequestHeading) {
		return ""
	}
	if selectionAt >= 0 {
		if selectionAt >= requestAt {
			return ""
		}
		// Manual selections contain a numbered block and end with a blank
		// line before the formatter adds the request heading.
		prefix := strings.TrimSpace(strings.Join(lines[selectionAt+1:requestAt], "\n"))
		first, _, _ := strings.Cut(prefix, "\n")
		if (first != "## Selection 1" && !strings.HasPrefix(first, "## Selection 1: ")) ||
			lines[requestAt-1] != "" {
			return ""
		}
	}
	for _, line := range lines[requestAt+1:] {
		if codexEditorMetadata(line) {
			return ""
		}
	}
	return strings.Join(lines[requestAt+1:], "\n")
}

func codexEditorRequestLine(line string) bool {
	line = strings.TrimSpace(line)
	return strings.HasPrefix(line, codexRequestHeading) || strings.HasPrefix(line, codexLegacyRequestHeading)
}

func codexEditorMetadata(line string) bool {
	line = strings.TrimSpace(line)
	for _, heading := range []string{codexIDEHeading, codexSelectionHeading, "## Selection ",
		"## Active file:", "## Active selection of the file:", "## Open tabs:",
		"# Files mentioned by the user:", "# Files pasted by the user:"} {
		if strings.HasPrefix(line, heading) {
			return true
		}
	}
	return codexEditorRequestLine(line)
}
