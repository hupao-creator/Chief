package agy

import (
	"context"
	"encoding/json"
	"math"
	"strings"
	"time"
	"unicode"

	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/platform/processgroup"
)

var _ plugin.AccountUsageReader = (*Adapter)(nil)

// Group names repeat in the tool result. Bound that expansion before building
// a transcript or sending the reading to a model.
const maxQuotaWindows = 128

type quotaWindow struct {
	ID               string  `json:"id"`
	Group            string  `json:"group"`
	Label            string  `json:"label"`
	Window           string  `json:"window,omitempty"`
	RemainingPercent float64 `json:"remainingPercent"`
	ResetsAt         string  `json:"resetsAt,omitempty"`
}

func (a *Adapter) ReadAccountUsage(ctx context.Context, cwd string) (json.RawMessage, error) {
	finish := func(windows []quotaWindow, note string) (json.RawMessage, error) {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		snapshot := object{"source": "Antigravity CLI usage", "observedAt": time.Now().UTC().Format(time.RFC3339Nano),
			"availability": "available", "windows": windows}
		if len(windows) == 0 {
			snapshot["availability"], snapshot["windows"], snapshot["note"] = "unknown", []quotaWindow{}, note
		}
		return json.Marshal(snapshot)
	}

	probe, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	path, err := a.host.ResolveExecutable(probe, "agy", cwd, "")
	if err != nil {
		return finish(nil, "Chief could not find the Antigravity CLI. Install agy 1.5.22 or later.")
	}
	env, err := a.host.Environment(probe)
	if err != nil {
		return finish(nil, "Chief could not load the Antigravity CLI environment. Try again.")
	}
	values := []string{"AGY_CLI_DISABLE_AUTO_UPDATE=true"}
	for key, value := range env {
		if key != "AGY_CLI_DISABLE_AUTO_UPDATE" {
			values = append(values, key+"="+value)
		}
	}
	version, err := processgroup.Run(probe, path, []string{"--version"}, cwd, values, 4096)
	if err != nil || version.ExitCode != 0 || !versionAtLeast(strings.TrimSpace(version.Stdout), [3]uint64{1, 5, 22}) {
		return finish(nil, "Chief needs a stable Antigravity CLI version 1.5.22 or later to check quota. Check agy --version and update agy.")
	}

	// The dedicated subcommand has no prompt or conversation fallback. Leave
	// account selection and authentication to this invocation of the native CLI.
	read, stop := context.WithTimeout(ctx, 30*time.Second)
	defer stop()
	result, err := processgroup.Run(read, path, []string{"usage", "--json"}, cwd, values, 512*1024)
	if err != nil || result.ExitCode != 0 {
		return finish(nil, "Antigravity could not read account quota. Check your sign-in and run agy usage in Terminal, then ask again.")
	}
	windows := parseUsage(result.Stdout)
	return finish(windows, "Chief could not read the quota windows in this Antigravity report. Remaining quota is unknown.")
}

func parseUsage(output string) []quotaWindow {
	var reply struct {
		Status         string `json:"status"`
		NumTurns       int    `json:"num_turns"`
		ConversationID string `json:"conversation_id"`
		Command        struct {
			Name string `json:"name"`
			Data struct {
				Groups []json.RawMessage `json:"groups"`
			} `json:"data"`
		} `json:"command"`
	}
	if json.Unmarshal([]byte(output), &reply) != nil || reply.Status != "SUCCESS" ||
		reply.Command.Name != "usage" || reply.NumTurns != 0 || reply.ConversationID != "" {
		return nil
	}
	var windows []quotaWindow
	for _, raw := range reply.Command.Data.Groups {
		var group struct {
			Name    string            `json:"name"`
			Buckets []json.RawMessage `json:"buckets"`
		}
		if json.Unmarshal(raw, &group) != nil || !quotaLabel(group.Name) {
			continue
		}
		for _, raw := range group.Buckets {
			var bucket struct {
				ID       string   `json:"id"`
				Name     string   `json:"name"`
				Window   string   `json:"window"`
				Fraction *float64 `json:"remaining_fraction"`
				Reset    string   `json:"reset_time"`
				Disabled bool     `json:"disabled"`
			}
			if json.Unmarshal(raw, &bucket) != nil || bucket.Disabled || !quotaLabel(bucket.ID) ||
				bucket.Fraction == nil || *bucket.Fraction < 0 || *bucket.Fraction > 1 {
				continue
			}
			if len(windows) == maxQuotaWindows {
				return nil
			}
			w := quotaWindow{ID: bucket.ID, Group: group.Name, Label: bucket.ID, RemainingPercent: math.Round(*bucket.Fraction*10000) / 100}
			if quotaLabel(bucket.Name) {
				w.Label = bucket.Name
			}
			if quotaLabel(bucket.Window) {
				w.Window = bucket.Window
			}
			if reset, err := time.Parse(time.RFC3339Nano, bucket.Reset); err == nil {
				w.ResetsAt = reset.UTC().Format(time.RFC3339Nano)
			}
			windows = append(windows, w)
		}
	}
	return windows
}

func quotaLabel(text string) bool {
	return strings.TrimSpace(text) != "" && len(text) <= 256 && strings.IndexFunc(text, unicode.IsControl) == -1
}
