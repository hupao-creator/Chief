package pi

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/platform/nativehistory"
)

func (*Adapter) NativeHistoryIdentities(state json.RawMessage) []string {
	var binding struct {
		File string `json:"sessionFile"`
	}
	_ = json.Unmarshal(state, &binding)
	return []string{binding.File}
}

func (a *Adapter) SampleNativeTasks(ctx context.Context, req plugin.NativeHistoryRequest) ([]plugin.NativeTask, error) {
	env, err := inheritedEnvironment(ctx, a.host)
	if err != nil {
		return nil, err
	}
	agent := env["PI_CODING_AGENT_DIR"]
	if agent == "" {
		agent = filepath.Join(env["HOME"], ".pi", "agent")
	}
	agent = historyPath(agent, req.Cwd, env["HOME"])
	global := env["PI_CODING_AGENT_SESSION_DIR"]
	project := global
	if global == "" {
		global, err = historySessionDir(filepath.Join(agent, "settings.json"))
		if err != nil {
			return nil, err
		}
		project, err = historySessionDir(filepath.Join(req.Cwd, ".pi", "settings.json"))
		if err != nil {
			return nil, err
		}
	}
	if global == "" {
		global = filepath.Join(agent, "sessions")
	}
	roots := []string{historyPath(global, req.Cwd, env["HOME"])}
	if project != "" {
		if path := historyPath(project, req.Cwd, env["HOME"]); path != roots[0] {
			roots = append([]string{path}, roots...)
		}
	}
	var tasks []plugin.NativeTask
	var partial error
	privateRoot, _ := filepath.EvalSymlinks(a.host.HarnessDataRoot)
	seen := map[string]bool{}
	for _, root := range roots {
		if resolved, err := filepath.EvalSymlinks(root); err == nil {
			root = resolved
		}
		files, err := nativehistory.JSONL(ctx, root, plugin.NativeHistoryCandidates/len(roots))
		if err != nil {
			partial = err
			continue
		}
		for _, path := range files {
			if req.Owned(path) {
				continue
			}
			// Chief puts Pi session files under its own harness data root.
			rel, err := filepath.Rel(privateRoot, path)
			if privateRoot != "" && err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
				continue
			}
			id, recent, err := piHistoryBranch(ctx, path)
			if err != nil {
				partial = err
				continue
			}
			if id == "" || len(recent) == 0 || seen[id] {
				continue
			}
			seen[id] = true
			tasks = append(tasks, recent...)
			if len(seen) == plugin.NativeHistorySessions {
				return tasks, partial
			}
		}
	}
	return tasks, partial
}

func historyPath(path, cwd, home string) string {
	if path == "~" {
		return home
	}
	if strings.HasPrefix(path, "~/") {
		return filepath.Join(home, path[2:])
	}
	if !filepath.IsAbs(path) {
		return filepath.Join(cwd, path)
	}
	return filepath.Clean(path)
}

func historySessionDir(path string) (string, error) {
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, 1<<20))
	if err != nil {
		return "", err
	}
	var settings struct{ SessionDir string }
	err = json.Unmarshal(data, &settings)
	return settings.SessionDir, err
}

func piHistoryBranch(ctx context.Context, path string) (string, []plugin.NativeTask, error) {
	type entry struct {
		parent, text string
		user         bool
		reply        plugin.NativeModelUse
	}
	entries := map[string]entry{}
	session, leaf := "", ""
	version := 0
	var legacy []plugin.NativeTask
	legacyRequest := false
	valid := true
	err := nativehistory.ReadJSONL(ctx, path, func(line []byte) {
		var row struct {
			Type, ID, ParentID, ParentSession string
			Version                           int
			Timestamp                         json.RawMessage
			Message                           struct {
				Role, Model, Provider, StopReason string
				Timestamp                         json.RawMessage
				Content                           json.RawMessage
			}
		}
		if json.Unmarshal(line, &row) != nil {
			return
		}
		if session == "" {
			if row.Type == "session" {
				if row.ParentSession != "" {
					valid = false
				}
				session, version = row.ID, row.Version
			}
			return
		}
		item := entry{parent: row.ParentID}
		if row.Type == "message" {
			item.user = row.Message.Role == "user"
			if item.user {
				item.text = piHistoryText(row.Message.Content)
			} else if row.Message.Role == "assistant" && row.Message.Provider != "" && row.Message.Model != "" &&
				row.Message.StopReason != "error" && row.Message.StopReason != "aborted" {
				var at time.Time
				var ms int64
				if json.Unmarshal(row.Message.Timestamp, &ms) == nil && ms > 0 {
					at = time.UnixMilli(ms)
				} else {
					_ = json.Unmarshal(row.Timestamp, &at)
				}
				item.reply = plugin.NativeModelUse{Model: model.DispatchModel{Provider: row.Message.Provider, Model: row.Message.Model}, UsedAt: at}
			}
		}
		// Linear files have no parent IDs. Each user entry, including a
		// filtered expansion, starts a new attribution boundary.
		if version < 2 {
			if item.user {
				legacyRequest = item.text != ""
				if legacyRequest {
					legacy = append(legacy, plugin.NativeTask{Text: item.text})
					if len(legacy) > plugin.NativeHistoryTasksPerSession {
						legacy = legacy[1:]
					}
				}
			} else if legacyRequest && !item.reply.UsedAt.IsZero() {
				legacy[len(legacy)-1].NativeModelUse = item.reply
				legacyRequest = false
			}
			return
		}
		if row.ID == "" {
			return
		}
		if _, duplicate := entries[row.ID]; duplicate {
			valid = false
			return
		}
		entries[row.ID] = item
		leaf = row.ID
	})
	if err != nil || !valid {
		return "", nil, err
	}
	if version < 2 {
		return session, legacy, nil
	}
	var tasks []plugin.NativeTask
	var reply plugin.NativeModelUse
	// Follow parents from the last native entry. An absent parent or cycle
	// makes the current branch ambiguous and the file ineligible.
	for steps := 0; leaf != ""; steps++ {
		row, ok := entries[leaf]
		if !ok || steps >= len(entries) {
			return "", nil, nil
		}
		if row.user {
			if row.text != "" && len(tasks) < plugin.NativeHistoryTasksPerSession {
				tasks = append(tasks, plugin.NativeTask{Text: row.text, NativeModelUse: reply})
			}
			reply = plugin.NativeModelUse{}
		} else if !row.reply.UsedAt.IsZero() {
			reply = row.reply
		}
		leaf = row.parent
	}
	return session, tasks, nil
}

func piHistoryText(content json.RawMessage) string {
	var text string
	if json.Unmarshal(content, &text) != nil {
		var blocks []struct{ Type, Text string }
		if json.Unmarshal(content, &blocks) != nil {
			return ""
		}
		var texts []string
		for _, part := range blocks {
			if part.Type == "text" {
				texts = append(texts, part.Text)
			}
		}
		text = strings.Join(texts, "\n")
	}
	return plugin.NativeTaskExcerpt(piHumanRequest(text))
}

var (
	piFileHeader  = regexp.MustCompile(`^<file name="/[^"\r\n]+">`)
	piSkillHeader = regexp.MustCompile(`^<skill name="[^"\r\n]+" location="/[^"\r\n]+">\nReferences are relative to /[^\r\n]+\.\n\n`)
)

// Pi concatenates CLI file expansions before the request and puts an expanded
// skill before its arguments. Their bodies are not escaped. Accept only a
// complete leading envelope and omit ambiguous or leftover delimiters.
func piHumanRequest(text string) string {
	text = strings.TrimSpace(text)
	for strings.HasPrefix(text, "<file ") {
		header := piFileHeader.FindStringIndex(text)
		if header == nil {
			return ""
		}
		body, rest, ok := strings.Cut(text[header[1]:], "</file>")
		if !ok || containsPiExpansion(body) {
			return ""
		}
		if rest == "" {
			return ""
		}
		rest, ok = strings.CutPrefix(rest, "\n")
		if !ok {
			return ""
		}
		text = rest
	}
	if strings.HasPrefix(text, "<skill ") {
		header := piSkillHeader.FindStringIndex(text)
		if header == nil {
			return ""
		}
		body, rest, ok := strings.Cut(text[header[1]:], "</skill>")
		if !ok || !strings.HasSuffix(body, "\n") || containsPiExpansion(body) {
			return ""
		}
		text, ok = strings.CutPrefix(rest, "\n\n")
		if !ok {
			return ""
		}
	}
	if containsPiExpansion(text) || strings.HasPrefix(strings.TrimSpace(text), "/skill:") {
		return ""
	}
	return text
}

func containsPiExpansion(text string) bool {
	for _, marker := range []string{"<file ", "</file", "<skill ", "</skill"} {
		if strings.Contains(text, marker) {
			return true
		}
	}
	return false
}
