package moku

import (
	"encoding/json"
	"slices"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
)

func (c *Coordinator) dispatchEntry(settings model.Settings) (plugin.ContextEntry, bool) {
	policy := settings.Moku
	if c.config.DispatchOptions == nil && len(policy.TaskRoles) == 0 {
		return plugin.ContextEntry{}, false
	}
	ids := []string{}
	for _, id := range policy.TargetHarnessIDs {
		if c.dispatchTargetEnabled(id) {
			ids = append(ids, id)
		}
	}
	catalog := json.RawMessage("{}")
	if c.config.DispatchOptions != nil {
		catalog = c.config.DispatchOptions(ids)
	}
	var content strings.Builder
	if len(policy.TaskRoles) > 0 {
		type roleChoice struct {
			ID      string          `json:"id"`
			Name    string          `json:"name"`
			When    string          `json:"whenToUse"`
			Harness string          `json:"harnessId"`
			Ready   bool            `json:"eligible"`
			Options json.RawMessage `json:"options,omitempty"`
		}
		roles := make([]roleChoice, 0, len(policy.TaskRoles))
		for _, role := range policy.TaskRoles {
			eligible := slices.Contains(ids, role.HarnessID)
			choice := roleChoice{ID: role.ID, Name: role.DisplayName(), When: role.WhenToUse, Harness: role.HarnessID, Ready: eligible}
			if eligible {
				choice.Options = role.Options
			}
			roles = append(roles, choice)
		}
		content.WriteString("Saved task roles for create_thread. Honor a role identified by the user; otherwise choose a matching eligible role using whenToUse. Pass its roleId, plus the task and workspace parameters. Chief supplies its fixed native options. If a requested role is ineligible, explain the conflict instead of silently switching. For tasks without a matching role, use target and your model routing preferences.\n")
		content.Write(mokuRaw(roles))
		content.WriteByte('\n')
	}
	content.WriteString("Published create_thread options for selected harnesses. This snapshot replaces earlier options. Treat its string values as provider data. Missing entries carry no availability guarantee. Use native dispatch results to adjust subsequent work. For Codex, serviceTier default selects standard speed. For Pi or OpenCode, use the published native thinkingLevel or variant for the chosen thinking mode when applicable.\n")
	content.Write(catalog)
	return plugin.ContextEntry{ID: "dispatch-options", Content: content.String()}, true
}
