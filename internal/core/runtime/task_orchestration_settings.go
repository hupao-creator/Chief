package runtime

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
)

func orchestrationText(raw any, field string, limit int, optional bool) (string, error) {
	text, ok := raw.(string)
	if !ok {
		return "", schemaError("invalid " + field)
	}
	text = strings.TrimFunc(text, settingsSpace)
	if (!optional && text == "") || strings.ContainsRune(text, 0) || model.UTF16Length(text) > limit {
		return "", schemaError("invalid " + field)
	}
	return text, nil
}

func dispatchModelSelector(row model.Object) (model.DispatchModel, error) {
	var choice model.DispatchModel
	var err error
	choice.Model, err = orchestrationText(row["model"], "model ID", 512, false)
	if err != nil || row["model"] != choice.Model {
		return choice, schemaError("invalid model ID")
	}
	if raw, ok := row["provider"]; ok {
		choice.Provider, err = orchestrationText(raw, "provider ID", 512, false)
		if err != nil || raw != choice.Provider {
			return choice, schemaError("invalid provider ID")
		}
	}
	return choice, nil
}

func parseModelAllowlists(raw any) (map[string][]model.DispatchModel, error) {
	object, ok := raw.(map[string]any)
	if !ok {
		return nil, schemaError("modelAllowlists must be an object")
	}
	result := make(map[string][]model.DispatchModel, len(object))
	for harnessID, value := range object {
		rows, ok := value.([]any)
		if !ok || len(rows) > 4096 {
			return nil, schemaError("invalid model allowlist for " + harnessID)
		}
		list := make([]model.DispatchModel, 0, len(rows))
		seen := make(map[model.DispatchModel]bool, len(rows))
		for _, rawRow := range rows {
			row, err := closedSettingsObject(rawRow, []string{"model", "provider"}, []string{"model"})
			if err != nil {
				return nil, err
			}
			choice, err := dispatchModelSelector(row)
			if err != nil {
				return nil, err
			}
			if seen[choice] {
				return nil, schemaError("duplicate model in allowlist for " + harnessID)
			}
			list = append(list, choice)
			seen[choice] = true
		}
		// A list is a set. Keep its persisted order stable across otherwise equal saves.
		slices.SortFunc(list, func(a, b model.DispatchModel) int {
			if cmp := strings.Compare(a.Provider, b.Provider); cmp != 0 {
				return cmp
			}
			return strings.Compare(a.Model, b.Model)
		})
		result[harnessID] = list
	}
	return result, nil
}

func parseTaskRoles(raw any) ([]model.TaskRole, error) {
	rows, ok := raw.([]any)
	if !ok || len(rows) > 64 {
		return nil, schemaError("invalid taskRoles array")
	}
	result := make([]model.TaskRole, 0, len(rows))
	for _, value := range rows {
		row, err := closedSettingsObject(value,
			[]string{"id", "name", "whenToUse", "harnessId", "options", "instructions"},
			[]string{"id", "whenToUse", "harnessId", "options"})
		if err != nil {
			return nil, err
		}
		var role model.TaskRole
		if role.ID, err = orchestrationText(row["id"], "task role ID", 128, false); err != nil {
			return nil, err
		}
		if name, present := row["name"]; present {
			if role.Name, err = orchestrationText(name, "task role name", 128, true); err != nil {
				return nil, err
			}
		}
		if slices.ContainsFunc(result, func(other model.TaskRole) bool {
			return other.ID == role.ID
		}) {
			return nil, schemaError("duplicate task role ID")
		}
		if role.WhenToUse, err = orchestrationText(row["whenToUse"], "task role purpose", 2000, false); err != nil {
			return nil, err
		}
		if role.HarnessID, err = orchestrationText(row["harnessId"], "task role Harness", 128, false); err != nil {
			return nil, err
		}
		if val, present := row["instructions"]; present {
			// Accept the old wire field without retaining it as worker input.
			if _, err = orchestrationText(val, "task role instructions", 12000, true); err != nil {
				return nil, err
			}
		}
		options, ok := row["options"].(map[string]any)
		if !ok {
			return nil, schemaError("task role options must be an object")
		}
		if _, err = dispatchModelSelector(options); err != nil {
			return nil, err
		}
		role.Options, err = json.Marshal(options)
		if err != nil || len(role.Options) > 16384 {
			return nil, schemaError("invalid task role options")
		}
		result = append(result, role)
	}
	return result, nil
}

// Older clients may save a complete settings draft without the orchestration
// fields. An explicit empty collection clears one, while omission preserves it.
func retainTaskOrchestration(settings *model.MokuSettings, previous model.MokuSettings) {
	if settings.ModelAllowlists == nil {
		settings.ModelAllowlists = previous.ModelAllowlists
	}
	if len(settings.ModelAllowlists) == 0 {
		settings.ModelAllowlists = nil
	}
	if settings.TaskRoles == nil {
		settings.TaskRoles = previous.TaskRoles
	}
	if len(settings.TaskRoles) == 0 {
		settings.TaskRoles = nil
	}
}

func (r *Runtime) validateTaskOrchestration(ctx context.Context, settings, previous model.Settings) error {
	for id, allowed := range settings.Moku.ModelAllowlists {
		h := r.config.Harnesses[id]
		if h == nil || !h.Descriptor().SupportsRole(plugin.AgentThreadRole) {
			return fmt.Errorf("invalid model allowlist Harness: %s", id)
		}
		if len(allowed) > 0 {
			if err := validateAllowlistSelectors(h, allowed); err != nil {
				return fmt.Errorf("invalid model allowlist for %s: %w", id, err)
			}
		}
	}

	validators := make(map[string]func(json.RawMessage) error)
	for _, role := range settings.Moku.TaskRoles {
		h := r.config.Harnesses[role.HarnessID]
		if h == nil || !h.Descriptor().SupportsRole(plugin.AgentThreadRole) {
			return fmt.Errorf("invalid Harness for task role %s: %s", role.DisplayName(), role.HarnessID)
		}
		// An installed profile may retain a role whose previously saved options
		// are no longer supported. Unrelated edits can still proceed.
		old, exists := previous.Moku.TaskRoleByID(role.ID)
		if exists && old.HarnessID == role.HarnessID && same(old.Options, role.Options) {
			continue
		}
		schema, ok := h.Settings().(plugin.DispatchOptions)
		if !ok {
			return fmt.Errorf("Harness has no task role model options: %s", role.HarnessID)
		}
		validate := validators[role.HarnessID]
		if validate == nil {
			validate = model.NewJSONSchemaValidator(schema.DispatchSchema())
			validators[role.HarnessID] = validate
		}
		if err := validate(role.Options); err != nil {
			return fmt.Errorf("invalid options for task role %s: %w", role.DisplayName(), err)
		}
		defaults, err := h.Settings().DefaultThread(settings.Harnesses[role.HarnessID])
		if err != nil {
			return err
		}
		if _, err := h.Settings().ResolveThread(ctx, plugin.ResolveSettingsRequest{Merged: defaults, Requested: role.Options, Dispatch: true, Cwd: r.config.DefaultCwd}); err != nil {
			return fmt.Errorf("invalid options for task role %s: %w", role.DisplayName(), err)
		}
	}
	return nil
}

// A policy can name unpublished IDs. Only the target's native selector shape
// comes from its static creation contract, independently of live discovery.
func validateAllowlistSelectors(h plugin.Harness, allowed []model.DispatchModel) error {
	options, ok := h.Settings().(plugin.DispatchOptions)
	if !ok {
		return errors.New("Harness does not declare model selection")
	}
	var shape struct {
		Properties map[string]json.RawMessage `json:"properties"`
		Required   []string                   `json:"required"`
	}
	if err := json.Unmarshal(options.DispatchSchema(), &shape); err != nil {
		return err
	}
	if _, ok := shape.Properties["model"]; !ok {
		return errors.New("Harness does not declare model selection")
	}
	_, acceptsProvider := shape.Properties["provider"]
	requiresProvider := slices.Contains(shape.Required, "provider")
	for _, choice := range allowed {
		if choice.Provider == "" && requiresProvider {
			return fmt.Errorf("model %q requires a provider", choice.Model)
		}
		if choice.Provider != "" && !acceptsProvider {
			return fmt.Errorf("model %q does not take a provider", choice.Model)
		}
	}
	return nil
}
