package codex

import (
	"context"
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"time"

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
	for _, archived := range []bool{false, true} {
		params := Map{"limit": 24, "sortKey": "updated_at", "archived": archived, "sourceKinds": sources}
		for {
			list, err := server.Call(ctx, "thread/list", params)
			if err != nil {
				partial = err
				break
			}
			rows, ok := list["data"].([]any)
			if !ok {
				partial = errors.New("Codex did not return a native thread list")
				break
			}
			end := false
			for _, value := range rows {
				thread := obj(value)
				if sec := int64(num(thread["updatedAt"])); sec > 0 && req.Window.Earlier(time.Unix(sec+1, 0)) {
					end = true
					break
				}
				id, source := str(thread["id"]), str(thread["source"])
				parent := str(thread["forkedFromId"])
				origin := strings.ToLower(str(thread["originator"]))
				if id == "" || req.Owned(id) || (parent != "" && req.Owned(parent)) || !slices.Contains(sources, source) ||
					strings.Contains(origin, "chief") || strings.Contains(origin, "mokusei") || strings.Contains(origin, "openagent") || (source == "appServer" && origin == "") {
					continue
				}
				recent, err := codexThreadTasks(ctx, server, home, thread, archived, req.Window)
				if err != nil {
					partial = err
				}
				tasks = append(tasks, recent...)
				if len(tasks) >= plugin.NativeHistorySampleSize {
					return tasks, partial
				}
			}
			cursor := str(list["nextCursor"])
			if end || cursor == "" || cursor == params["cursor"] {
				break
			}
			params["cursor"] = cursor
		}
	}
	return tasks, partial
}

func codexThreadTasks(ctx context.Context, server *AppServer, home string, thread Map, archived bool, window *plugin.NativeHistoryWindow) ([]plugin.NativeTask, error) {
	id, source := str(thread["id"]), str(thread["source"])
	params := Map{"threadId": id, "itemsView": "full", "sortDirection": "desc", "limit": plugin.NativeHistorySampleSize}
	var tasks []plugin.NativeTask
	var history map[string]*historyTurn
	var partial error
	for {
		page, err := server.Call(ctx, "thread/turns/list", params)
		if err != nil {
			return tasks, err
		}
		for _, value := range arr(page["data"]) {
			turn := obj(value)
			if end := int64(num(turn["completedAt"])); end > 0 && window.Earlier(time.Unix(end+1, 0)) {
				return tasks, partial
			}
			if history == nil {
				history, partial = codexTurnHistory(ctx, home, str(thread["path"]), id, archived)
			}
			record := history[str(turn["id"])]
			items := arr(turn["items"])
			firstUser := slices.IndexFunc(items, func(v any) bool { return obj(v)["type"] == "userMessage" })
			replied := false
			for i := len(items) - 1; i >= 0; i-- {
				item := obj(items[i])
				if item["type"] == "agentMessage" {
					replied = true
					continue
				}
				if item["type"] != "userMessage" {
					continue
				}
				blocks := arr(item["content"])
				text := codexNativeUserTask(source, blocks)
				if text == "" {
					continue
				}
				var at time.Time
				if record != nil {
					var parts []string
					for _, v := range blocks {
						if block := obj(v); block["type"] == "text" {
							parts = append(parts, str(block["text"]))
						}
					}
					key := strings.Join(parts, "\x00")
					if times := record.userTimes[key]; len(times) > 0 {
						at = times[len(times)-1]
						record.userTimes[key] = times[:len(times)-1]
					}
				}
				// The first input opens the native turn. Later steering has its own time.
				if at.IsZero() && i == firstUser {
					if sec := int64(num(turn["startedAt"])); sec > 0 {
						at = time.Unix(sec, 0)
					}
				}
				if !window.Includes(at) {
					continue
				}
				task := plugin.NativeTask{Text: text, SentAt: at}
				if replied && record != nil {
					task.NativeModelUse = record.use
				}
				tasks = append(tasks, task)
				if len(tasks) == plugin.NativeHistorySampleSize {
					return tasks, partial
				}
			}
		}
		cursor := str(page["nextCursor"])
		if cursor == "" || cursor == params["cursor"] {
			return tasks, partial
		}
		params["cursor"] = cursor
	}
}

func codexNativeUserTask(source string, blocks []any) string {
	var texts []string
	for _, value := range blocks {
		block := obj(value)
		if block["type"] != "text" {
			continue
		}
		text := str(block["text"])
		if strings.TrimSpace(text) != "" {
			texts = append(texts, text)
		}
	}
	if len(texts) == 0 {
		return ""
	}
	first := strings.TrimSpace(texts[0])
	if strings.HasPrefix(first, "<send_user_message_question_reply>") {
		// The desktop serializes the question and control IDs beside the
		// answer. Only the answer was written or selected by the user.
		body, closed := strings.CutSuffix(strings.TrimPrefix(first, "<send_user_message_question_reply>"), "</send_user_message_question_reply>")
		var replies []struct{ Answer string }
		if len(texts) != 1 || !closed || json.Unmarshal([]byte(body), &replies) != nil {
			return ""
		}
		var answers []string
		for _, reply := range replies {
			if reply.Answer != "" {
				answers = append(answers, reply.Answer)
			}
		}
		return plugin.NativeTaskExcerpt(strings.Join(answers, "\n"))
	}
	if strings.HasPrefix(first, "# Files mentioned by the user:\n") {
		// Desktop image attachments also carry text wrappers with local
		// paths. An extra unrecognized text block has ambiguous authorship.
		for _, text := range texts[1:] {
			t := strings.TrimSpace(text)
			if t != "</image>" && !(strings.HasPrefix(t, `<image name="`) && strings.HasSuffix(t, ">") && !strings.Contains(t, "\n")) {
				return ""
			}
		}
		_, request, ok := strings.Cut(first, "\n## My request:\n")
		if !ok {
			return ""
		}
		return plugin.NativeTaskExcerpt(request)
	}
	if source == "vscode" {
		// The formatter assembles the text in one block. Additional text
		// blocks have no reliable request boundary.
		if len(texts) != 1 {
			return ""
		}
		return plugin.NativeTaskExcerpt(codexEditorRequest(texts[0]))
	}
	var human []string
	for _, text := range texts {
		if excerpt := plugin.NativeTaskExcerpt(text); excerpt != "" {
			human = append(human, excerpt)
		}
	}
	return plugin.NativeTaskExcerpt(strings.Join(human, "\n"))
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
