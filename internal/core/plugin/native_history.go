package plugin

import (
	"context"
	"encoding/json"
	"strings"
	"time"
	"unicode/utf8"
)

const NativeHistorySampleSize = 12

// NativeTaskHistory samples human inputs from the adapter's native store.
// Session identities are local exclusion keys and never accompany task text
// to the completion provider.
type NativeTaskHistory interface {
	SampleNativeTasks(context.Context, NativeHistoryRequest) ([]NativeTask, error)
	NativeHistoryIdentities(json.RawMessage) []string
}

type NativeTask struct {
	Text   string
	SentAt time.Time
	NativeModelUse
}

// Only recorded, per-message execution choices belong in this projection.
type NativeTaskConfiguration struct {
	Harness       string `json:"harness"`
	Provider      string `json:"provider,omitempty"`
	Model         string `json:"model,omitempty"`
	Effort        string `json:"effort,omitempty"`
	ServiceTier   string `json:"serviceTier,omitempty"`
	ThinkingLevel string `json:"thinkingLevel,omitempty"`
	Variant       string `json:"variant,omitempty"`
	Agent         string `json:"agent,omitempty"`
}

type NativeModelUse struct {
	Configuration NativeTaskConfiguration
	UsedAt        time.Time
}

type NativeHistoryRequest struct {
	Cwd      string
	Settings json.RawMessage
	Owned    func(string) bool
	Window   *NativeHistoryWindow
}

// Each source owns its window during a read. The newest earlier observation
// tells the caller which preceding week can still contribute a message.
type NativeHistoryWindow struct {
	After, Through time.Time
	LatestEarlier  time.Time
}

func (w *NativeHistoryWindow) Earlier(at time.Time) bool {
	if at.IsZero() || at.After(w.After) {
		return false
	}
	if at.After(w.LatestEarlier) {
		w.LatestEarlier = at
	}
	return true
}

func (w *NativeHistoryWindow) Includes(at time.Time) bool {
	return !at.IsZero() && !w.Earlier(at) && !at.After(w.Through)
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
