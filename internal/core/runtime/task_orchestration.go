package runtime

import (
	"encoding/json"
	"fmt"
	"slices"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/core/store"
)

// Recheck the role in the same transaction that publishes its Thread.
func (r *Runtime) checkTaskRole(tx *store.Tx, harnessID string, resolved json.RawMessage, role model.TaskRole) error {
	var saved struct{ Moku model.MokuSettings }
	if _, err := tx.Get("settings", &saved); err != nil {
		return err
	}
	latest, ok := saved.Moku.TaskRoleByID(role.ID)
	if !ok || !latest.Equal(role) || role.HarnessID != harnessID || !slices.Contains(saved.Moku.TargetHarnessIDs, harnessID) {
		return plugin.CallerError(fmt.Errorf("task role %q or its target changed; select an available role again", role.DisplayName()))
	}
	h, err := r.harness(harnessID)
	if err != nil {
		return err
	}
	source, ok := h.Settings().(plugin.ThreadModelSource)
	if !ok {
		return fmt.Errorf("harness %s cannot identify its selected task model", harnessID)
	}
	chosen, err := source.ThreadModel(resolved)
	if err != nil {
		return err
	}
	var requested model.DispatchModel
	if err := json.Unmarshal(role.Options, &requested); err != nil {
		return err
	}
	if chosen != requested {
		return plugin.CallerError(fmt.Errorf("harness %s did not select the model configured for task role %q", harnessID, role.DisplayName()))
	}
	return nil
}
