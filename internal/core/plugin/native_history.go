package plugin

import (
	"context"
	"encoding/json"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/hupao-creator/Chief/internal/core/model"
)

const (
	NativeHistorySessions        = 4
	NativeHistoryCandidates      = 24
	NativeHistoryTasksPerSession = 2
)

// NativeTaskHistory samples human inputs from the adapter's native store.
// Session identities are local exclusion keys and never accompany task text
// to the completion provider.
type NativeTaskHistory interface {
	SampleNativeTasks(context.Context, NativeHistoryRequest) ([]NativeTask, error)
	NativeHistoryIdentities(json.RawMessage) []string
}

// A task can inform a responsibility even if its native history does not
// identify the model that handled it. Model use is local routing evidence.
type NativeTask struct {
	Text string
	NativeModelUse
}

type NativeModelUse struct {
	Model  model.DispatchModel
	UsedAt time.Time
}

type NativeHistoryRequest struct {
	Cwd      string
	Settings json.RawMessage
	Owned    func(string) bool
}

func NativeTaskExcerpt(text string) string {
	text = strings.TrimSpace(text)
	if text == "" || strings.ContainsRune(text, 0) {
		return ""
	}
	for _, prefix := range []string{"<system-reminder", "<local-command", "<command-name>", "<task-notification", "<user-prompt-submit-hook", "<permissions instructions>", "<environment_context>", "<chief_run_context", "# AGENTS.md instructions", "# Context from my IDE setup:"} {
		if strings.HasPrefix(text, prefix) {
			return ""
		}
	}
	const limit = 700
	if len(text) > limit {
		end := limit
		for !utf8.RuneStart(text[end]) {
			end--
		}
		text = strings.TrimSpace(text[:end])
	}
	return text
}
