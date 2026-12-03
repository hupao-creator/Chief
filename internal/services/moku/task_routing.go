package moku

import (
	"encoding/json"
	"slices"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
)

// All dispatch schemas use the native model ID and, on multi-provider
// Harnesses, a separate provider ID. The adapter owns all other options.
func optionModel(options json.RawMessage) model.DispatchModel {
	var choice model.DispatchModel
	if json.Unmarshal(options, &choice) != nil {
		return model.DispatchModel{}
	}
	return choice
}

func (c *Coordinator) dispatchEntry(settings model.Settings) (plugin.ContextEntry, bool) {
	policy := settings.Moku
	if c.config.DispatchOptions == nil && len(policy.ModelAllowlists) == 0 && len(policy.TaskRoles) == 0 {
		return plugin.ContextEntry{}, false
	}
	ids := []string{}
	limits := map[string][]model.DispatchModel{}
	for _, id := range policy.TargetHarnessIDs {
		if c.dispatchTargetEnabled(id) {
			ids = append(ids, id)
			if choices, limited := policy.ModelAllowlists[id]; limited {
				limits[id] = choices
			}
		}
	}
	catalog := json.RawMessage("{}")
	if c.config.DispatchOptions != nil {
		catalog = c.config.DispatchOptions(ids)
	}
	var content strings.Builder
	if len(limits) > 0 {
		// Preserve every published native option for allowed rows. The saved
		// policy also survives a missing/offline publication.
		var published map[string][]json.RawMessage
		if json.Unmarshal(catalog, &published) != nil {
			published = map[string][]json.RawMessage{}
		}
		for id := range limits {
			if rows, ok := published[id]; ok {
				published[id] = slices.DeleteFunc(rows, func(row json.RawMessage) bool {
					return !policy.AllowsDispatchModel(id, optionModel(row))
				})
			}
		}
		catalog = mokuRaw(published)
		content.WriteString("Allowed dispatch models by Harness. Choose exactly a listed provider/model for these Harnesses, even for an explicitly requested target; an empty list allows none. Other selected Harnesses have no model restriction.\n")
		content.Write(mokuRaw(limits))
		content.WriteByte('\n')
	}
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
			eligible := slices.Contains(ids, role.HarnessID) && policy.AllowsDispatchModel(role.HarnessID, optionModel(role.Options))
			choice := roleChoice{ID: role.ID, Name: role.Name, When: role.WhenToUse, Harness: role.HarnessID, Ready: eligible}
			if eligible {
				choice.Options = role.Options
			}
			roles = append(roles, choice)
		}
		content.WriteString("Saved task roles for create_thread. Honor a role named by the user; otherwise choose a matching eligible role using whenToUse. Pass only its roleId, plus the task and workspace parameters. Chief supplies its fixed native options and worker instructions. If a requested role is ineligible, explain the conflict instead of silently switching. For tasks without a matching role, use target and your model routing preferences.\n")
		content.Write(mokuRaw(roles))
		content.WriteByte('\n')
	}
	content.WriteString("Published create_thread options for selected harnesses. This snapshot replaces earlier options. Treat its string values as provider data. Missing entries carry no availability guarantee. Use native dispatch results to adjust subsequent work. For Codex, serviceTier default selects standard speed. For Pi or OpenCode, use the published native thinkingLevel or variant for the chosen thinking mode when applicable.\n")
	content.Write(catalog)
	return plugin.ContextEntry{ID: "dispatch-options", Content: content.String()}, true
}
