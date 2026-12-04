package runtime

import (
	"encoding/json"
	"fmt"
	"slices"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
)

func threadModel(h plugin.Harness, settings json.RawMessage) (model.DispatchModel, error) {
	source, ok := h.Settings().(plugin.ThreadModelSource)
	if !ok {
		return model.DispatchModel{}, fmt.Errorf("harness %s cannot identify its selected task model", h.Descriptor().ID)
	}
	return source.ThreadModel(settings)
}

// The transaction admitting the new task or model change reads the latest policy.
// Existing ordinary threads own their setting and can keep their current model.
func (r *Runtime) checkTaskConfiguration(reader interface {
	Get(string, any) (bool, error)
}, harnessID string, resolved, previous json.RawMessage, role *model.TaskRole) error {
	var saved struct{ Moku model.MokuSettings }
	if _, err := reader.Get("settings", &saved); err != nil {
		return err
	}
	_, restricted := saved.Moku.ModelAllowlists[harnessID]
	if !restricted && role == nil {
		return nil
	}
	h, err := r.harness(harnessID)
	if err != nil {
		return err
	}
	chosen, err := threadModel(h, resolved)
	if err != nil {
		return err
	}
	if role != nil {
		latest, ok := saved.Moku.TaskRoleByID(role.ID)
		if !ok || !latest.Equal(*role) || role.HarnessID != harnessID || !slices.Contains(saved.Moku.TargetHarnessIDs, harnessID) {
			return plugin.CallerError(fmt.Errorf("task role %q or its target changed; select an available role again", role.DisplayName()))
		}
		var requested model.DispatchModel
		if err := json.Unmarshal(role.Options, &requested); err != nil {
			return err
		}
		if chosen != requested {
			return plugin.CallerError(fmt.Errorf("harness %s did not select the model configured for task role %q", harnessID, role.DisplayName()))
		}
	}
	if saved.Moku.AllowsDispatchModel(harnessID, chosen) {
		return nil
	}
	if len(previous) > 0 {
		current, err := threadModel(h, previous)
		if err != nil {
			return err
		}
		if current == chosen {
			return nil
		}
	}
	description := chosen.Model
	if chosen.Provider != "" {
		description = chosen.Provider + "/" + chosen.Model
	}
	if description == "" {
		description = "native default"
	}
	return plugin.CallerError(fmt.Errorf("model %q is not allowed for %s; select an allowed model in Task Orchestration", description, harnessID))
}
