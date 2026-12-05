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

type roleCompletionSelection struct {
	Language        string                     `json:"language"`
	ChiefPreference string                     `json:"chiefPreference"`
	ChiefProfiles   map[string]json.RawMessage `json:"chiefProfiles"`
}

func (r *Runtime) generateRoleIdentity(ctx context.Context, raw json.RawMessage) (roleidentity.Identity, error) {
	var input struct {
		roleCompletionSelection
		WhenToUse string `json:"whenToUse"`
	}
	if err := model.Unmarshal(raw, &input); err != nil {
		return roleidentity.Identity{}, err
	}
	settings, _, err := r.Settings()
	if err != nil {
		return roleidentity.Identity{}, err
	}
	completion, options, err := r.roleCompletion(ctx, settings, input.roleCompletionSelection)
	if err != nil {
		return roleidentity.Identity{}, err
	}
	return roleidentity.Generate(ctx, completion, options, strings.TrimSpace(input.WhenToUse), input.Language)
}

// Capture the Chief tab's effective selection without saving the Settings visit or
// advancing Chief's conversation. Only staged changes overlay the current store snapshot.
func (r *Runtime) roleCompletion(ctx context.Context, settings model.Settings, input roleCompletionSelection) (plugin.PromptCompleter, json.RawMessage, error) {
	if input.ChiefPreference != "" {
		settings.Moku.HostHarnessPreference = input.ChiefPreference
	}
	for id, rawProfile := range input.ChiefProfiles {
		if err := r.checkExecutionHarness(id, plugin.ChiefHostRole); err != nil {
			return nil, nil, err
		}
		profile, err := r.config.Harnesses[id].Settings().Normalize(rawProfile)
		if err != nil {
			return nil, nil, err
		}
		input.ChiefProfiles[id] = profile
	}
	settings.Moku.ExecutionHarnesses = mergeProfiles(settings.Moku.ExecutionHarnesses, input.ChiefProfiles)
	if _, err := r.captureExecutionProfiles(ctx, &settings, "", ""); err != nil {
		return nil, nil, err
	}
	id := settings.Moku.HostHarnessPreference
	h := r.config.Harnesses[id]
	completion, ok := h.(plugin.PromptCompleter)
	if !ok {
		return nil, nil, fmt.Errorf("Chief host %s cannot generate a role identity", id)
	}
	profile := settings.Moku.ExecutionHarnesses[id]
	if len(profile) == 0 {
		return nil, nil, errors.New("missing Chief execution profile")
	}
	options, err := h.Settings().PromptSettings(profile, nil)
	return completion, options, err
}
