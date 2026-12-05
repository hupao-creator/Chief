package runtime

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/services/roleidentity"
)

// Capture the Chief tab's effective selection without saving the Settings visit or
// advancing Chief's conversation. Only staged changes overlay the current store snapshot.
func (r *Runtime) generateRoleIdentity(ctx context.Context, raw json.RawMessage) (roleidentity.Identity, error) {
	var input struct {
		WhenToUse       string                     `json:"whenToUse"`
		Language        string                     `json:"language"`
		ChiefPreference string                     `json:"chiefPreference"`
		ChiefProfiles   map[string]json.RawMessage `json:"chiefProfiles"`
	}
	if err := model.Unmarshal(raw, &input); err != nil {
		return roleidentity.Identity{}, err
	}
	settings, _, err := r.Settings()
	if err != nil {
		return roleidentity.Identity{}, err
	}
	if input.ChiefPreference != "" {
		settings.Moku.HostHarnessPreference = input.ChiefPreference
	}
	for id, rawProfile := range input.ChiefProfiles {
		if err := r.checkExecutionHarness(id, plugin.ChiefHostRole); err != nil {
			return roleidentity.Identity{}, err
		}
		profile, err := r.config.Harnesses[id].Settings().Normalize(rawProfile)
		if err != nil {
			return roleidentity.Identity{}, err
		}
		input.ChiefProfiles[id] = profile
	}
	settings.Moku.ExecutionHarnesses = mergeProfiles(settings.Moku.ExecutionHarnesses, input.ChiefProfiles)
	if _, err := r.captureExecutionProfiles(ctx, &settings, "", ""); err != nil {
		return roleidentity.Identity{}, err
	}
	id := settings.Moku.HostHarnessPreference
	h := r.config.Harnesses[id]
	completion, ok := h.(plugin.PromptCompleter)
	if !ok {
		return roleidentity.Identity{}, fmt.Errorf("Chief host %s cannot generate a role identity", id)
	}
	profile := settings.Moku.ExecutionHarnesses[id]
	if len(profile) == 0 {
		return roleidentity.Identity{}, errors.New("missing Chief execution profile")
	}
	options, err := h.Settings().PromptSettings(profile, nil)
	if err != nil {
		return roleidentity.Identity{}, err
	}
	return roleidentity.Generate(ctx, completion, options, strings.TrimSpace(input.WhenToUse), input.Language)
}
