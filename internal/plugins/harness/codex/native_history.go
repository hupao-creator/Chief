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

func (a *Adapter) SampleNativeTasks(ctx context.Context, req plugin.NativeHistoryRequest) ([]string, error) {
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
	var tasks []string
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
			var count int
			for _, row := range arr(page["data"]) {
				for _, value := range arr(obj(row)["items"]) {
					item := obj(value)
					if item["type"] != "userMessage" {
						continue
					}
					var content []string
					for _, part := range arr(item["content"]) {
						if block := obj(part); block["type"] == "text" {
							if excerpt := plugin.NativeTaskExcerpt(codexHumanRequest(source, str(block["text"]))); excerpt != "" {
								content = append(content, excerpt)
							}
						}
					}
					if text := plugin.NativeTaskExcerpt(strings.Join(content, "\n")); text != "" {
						tasks = append(tasks, text)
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

// The VS Code client places editor context and the typed request in one native
// user item. It appends the request heading after the context, which can itself
// contain headings copied from the editor.
func codexHumanRequest(source, text string) string {
	if source != "vscode" {
		return text
	}
	text = strings.ReplaceAll(text, "\r\n", "\n")
	const context = "# Context from my IDE setup:"
	_, editor, wrapped := strings.Cut("\n"+text, "\n"+context+"\n")
	if !wrapped {
		return text
	}
	editor = "\n" + editor
	const request = "\n## My request:\n"
	index := strings.LastIndex(editor, request)
	if index < 0 {
		return ""
	}
	return editor[index+len(request):]
}
