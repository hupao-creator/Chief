package runtime

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"slices"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/services/roleidentity"
)

type teamTargetOption struct {
	HarnessID string          `json:"harnessId"`
	Options   json.RawMessage `json:"options"`
}

type teamSuggestion struct {
	teamTargetOption
	Name      string   `json:"name"`
	WhenToUse string   `json:"whenToUse"`
	Sources   []string `json:"sources"`
}

type teamRecommendation struct {
	Status        string           `json:"status"`
	Roles         []teamSuggestion `json:"roles,omitempty"`
	FailedSources []string         `json:"failedSources,omitempty"`
}

func (r *Runtime) recommendTeam(ctx context.Context, raw json.RawMessage) (teamRecommendation, error) {
	var input struct {
		roleCompletionSelection
		Targets          []teamTargetOption `json:"targets"`
		TargetHarnessIDs *[]string          `json:"targetHarnessIds"`
	}
	if err := model.Unmarshal(raw, &input); err != nil {
		return teamRecommendation{}, err
	}
	ctx, cancelOperation := r.operationContext(ctx)
	defer cancelOperation()
	ctx, cancel := context.WithTimeout(ctx, 105*time.Second)
	defer cancel()
	settings, _, err := r.Settings()
	if err != nil {
		return teamRecommendation{}, err
	}
	if input.TargetHarnessIDs != nil {
		settings.Moku.TargetHarnessIDs = *input.TargetHarnessIDs
	}
	options, targets := r.recommendationTargets(ctx, settings, input.Targets)
	if len(targets) == 0 {
		return teamRecommendation{Status: "noTargets"}, ctx.Err()
	}
	evidence, failed, err := r.nativeTaskEvidence(ctx, settings)
	if err != nil {
		return teamRecommendation{}, err
	}
	response := teamRecommendation{Status: "noHistory", FailedSources: failed}
	if len(evidence) == 0 {
		return response, nil
	}
	completion, promptSettings, err := r.roleCompletion(ctx, settings, input.roleCompletionSelection)
	if err != nil {
		return teamRecommendation{}, err
	}
	suggestions, err := roleidentity.RecommendTeam(ctx, completion, promptSettings, input.Language, evidence, targets)
	if err != nil {
		return teamRecommendation{}, err
	}
	response.Status = "noSuggestions"
	sourceByEvidence := make(map[string]string, len(evidence))
	for _, item := range evidence {
		sourceByEvidence[item.ID] = item.Harness
	}
	for _, suggestion := range suggestions {
		row := teamSuggestion{teamTargetOption: options[suggestion.Target], Name: suggestion.Name, WhenToUse: suggestion.WhenToUse}
		for _, id := range suggestion.Evidence {
			harness := sourceByEvidence[id]
			if !slices.Contains(row.Sources, harness) {
				row.Sources = append(row.Sources, harness)
			}
		}
		response.Roles = append(response.Roles, row)
	}
	if len(response.Roles) > 0 {
		response.Status = "ready"
	}
	return response, nil
}

func (r *Runtime) recommendationTargets(ctx context.Context, settings model.Settings, requested []teamTargetOption) (map[string]teamTargetOption, []roleidentity.TeamTarget) {
	var publication map[string][]model.DispatchModel
	if err := json.Unmarshal(r.DispatchOptions(settings.Moku.TargetHarnessIDs), &publication); err != nil {
		return nil, nil
	}
	byID := make(map[string]teamTargetOption)
	var targets []roleidentity.TeamTarget
	for _, option := range requested {
		id := option.HarnessID
		if r.config.DisabledHarnesses[id] != "" || !slices.Contains(settings.Moku.TargetHarnessIDs, id) {
			continue
		}
		object, err := model.DecodeObject(option.Options)
		if err != nil {
			continue
		}
		choice, err := dispatchModelSelector(object)
		if err != nil || !slices.ContainsFunc(publication[id], func(entry model.DispatchModel) bool {
			return entry == choice
		}) || slices.ContainsFunc(targets, func(target roleidentity.TeamTarget) bool {
			return target.Harness == id && target.Model == choice
		}) {
			continue
		}
		role := model.TaskRole{HarnessID: id, Options: option.Options, WhenToUse: "Team recommendation"}
		candidate := settings
		candidate.Moku.TaskRoles = []model.TaskRole{role}
		if err := r.validateTaskRoles(ctx, candidate, model.Settings{}); err != nil {
			continue
		}
		key := fmt.Sprintf("target-%d", len(targets)+1)
		targets = append(targets, roleidentity.TeamTarget{ID: key, Harness: id, Model: choice})
		byID[key] = option
	}
	return byID, targets
}

func (r *Runtime) nativeTaskEvidence(ctx context.Context, settings model.Settings) ([]roleidentity.TaskEvidence, []string, error) {
	snapshot := r.config.Store.Snapshot()
	owned := map[string]bool{}
	remember := func(record model.SessionRecord) {
		if source, ok := r.config.Harnesses[record.HarnessID].(plugin.NativeTaskHistory); ok {
			for _, nativeID := range source.NativeHistoryIdentities(record.SessionState) {
				if nativeID != "" {
					owned[nativeHistoryKey(record.HarnessID, nativeID)] = true
				}
			}
		}
	}
	// Existing profiles may predate provenance records. Use only the native
	// identity from retained ordinary, Chief and private records as exclusions.
	for _, key := range snapshot.Keys("thread:") {
		var record model.SessionRecord
		if _, err := snapshot.Get(key, &record); err != nil {
			return nil, nil, err
		}
		remember(record)
	}
	for _, key := range snapshot.Keys("private-session:") {
		var session struct{ Record model.SessionRecord }
		if _, err := snapshot.Get(key, &session); err != nil {
			return nil, nil, err
		}
		remember(session.Record)
	}

	type sourceResult struct {
		id    string
		tasks []string
		err   error
	}
	ids := r.harnessIDs()
	results := make(chan sourceResult, len(ids))
	count := 0
	for _, id := range ids {
		source, ok := r.config.Harnesses[id].(plugin.NativeTaskHistory)
		if !ok || r.config.DisabledHarnesses[id] != "" {
			continue
		}
		count++
		go func() {
			sampleCtx, cancel := context.WithTimeout(ctx, 22*time.Second)
			defer cancel()
			tasks, err := source.SampleNativeTasks(sampleCtx, plugin.NativeHistoryRequest{
				Cwd: r.config.DefaultCwd, Settings: settings.Harnesses[id], Owned: func(nativeID string) bool {
					key := nativeHistoryKey(id, nativeID)
					return owned[key] || r.config.Store.Snapshot().Has(key)
				},
			})
			results <- sourceResult{id: id, tasks: tasks, err: err}
		}()
	}
	bySource := map[string]sourceResult{}
	for range count {
		result := <-results
		bySource[result.id] = result
	}
	if err := ctx.Err(); err != nil {
		return nil, nil, err
	}
	var evidence []roleidentity.TaskEvidence
	var failed []string
	seen := map[string]bool{}
	for _, id := range ids {
		result := bySource[id]
		if result.err != nil {
			failed = append(failed, id)
		}
		for _, text := range result.tasks[:min(len(result.tasks), plugin.NativeHistorySessions*plugin.NativeHistoryTasksPerSession)] {
			text = plugin.NativeTaskExcerpt(text)
			if text == "" || seen[text] {
				continue
			}
			seen[text] = true
			evidence = append(evidence, roleidentity.TaskEvidence{ID: fmt.Sprintf("task-%d", len(evidence)+1), Harness: id, Text: text})
		}
	}
	return evidence, failed, nil
}

func nativeHistoryKey(harness, id string) string {
	return fmt.Sprintf("native-history-owned:%s:%x", harness, sha256.Sum256([]byte(id)))
}

func (r *Runtime) rememberNativeHistoryOwner(tx *store.Tx, record model.SessionRecord) error {
	source, ok := r.config.Harnesses[record.HarnessID].(plugin.NativeTaskHistory)
	if !ok {
		return nil
	}
	for _, id := range source.NativeHistoryIdentities(record.SessionState) {
		if id == "" {
			continue
		}
		key := nativeHistoryKey(record.HarnessID, id)
		var registered bool
		ok, err := tx.Get(key, &registered)
		if err != nil {
			return err
		}
		if !ok {
			if err := tx.Put(key, true); err != nil {
				return err
			}
		}
	}
	return nil
}
