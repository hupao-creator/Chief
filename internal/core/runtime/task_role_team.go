package runtime

import (
	"cmp"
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
	catalog := r.teamCatalog(ctx, settings, input.Targets)
	if len(catalog) == 0 {
		return teamRecommendation{Status: "noTargets"}, ctx.Err()
	}
	tasks, failed, err := r.nativeTaskEvidence(ctx, settings)
	if err != nil {
		return teamRecommendation{}, err
	}
	response := teamRecommendation{Status: "noHistory", FailedSources: failed}
	if len(tasks) == 0 {
		return response, nil
	}
	evidence, targets, options := r.teamChoices(ctx, settings, tasks, catalog, time.Now())
	if len(targets) == 0 {
		response.Status = "noRecentModels"
		return response, ctx.Err()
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

type teamRoute struct {
	harness string
	model.DispatchModel
}

type sampledTeamTask struct {
	harness string
	plugin.NativeTask
}

func (task sampledTeamTask) route() teamRoute {
	return teamRoute{task.harness, task.Model}
}

func (r *Runtime) teamCatalog(ctx context.Context, settings model.Settings, requested []teamTargetOption) map[teamRoute][]teamTargetOption {
	var publication map[string][]model.DispatchModel
	if err := json.Unmarshal(r.DispatchOptions(settings.Moku.TargetHarnessIDs), &publication); err != nil {
		return nil
	}
	published := map[teamRoute]bool{}
	for id, choices := range publication {
		if r.config.DisabledHarnesses[id] == "" {
			for _, choice := range choices {
				published[teamRoute{id, choice}] = true
			}
		}
	}
	catalog := map[teamRoute][]teamTargetOption{}
	for _, option := range requested {
		var choice model.DispatchModel
		if json.Unmarshal(option.Options, &choice) == nil {
			key := teamRoute{option.HarnessID, choice}
			// Establish at least one admissible option before reading history.
			// Once it exists, defer further native validation to observed models.
			if published[key] && (len(catalog) > 0 || r.validTeamOption(ctx, settings, option)) {
				catalog[key] = append(catalog[key], option)
			}
		}
	}
	return catalog
}

func (r *Runtime) validTeamOption(ctx context.Context, settings model.Settings, option teamTargetOption) bool {
	settings.Moku.TaskRoles = []model.TaskRole{{HarnessID: option.HarnessID, Options: option.Options, WhenToUse: "Team recommendation"}}
	return r.validateTaskRoles(ctx, settings, model.Settings{}) == nil
}

const teamModelWindow = 30 * 24 * time.Hour

func (r *Runtime) teamChoices(ctx context.Context, settings model.Settings, tasks []sampledTeamTask, catalog map[teamRoute][]teamTargetOption, now time.Time) ([]roleidentity.TaskEvidence, []roleidentity.TeamTarget, map[string]teamTargetOption) {
	type usage struct {
		route  teamRoute
		count  int
		latest time.Time
	}
	since := now.Add(-teamModelWindow)
	recent := func(task sampledTeamTask) bool {
		return !task.UsedAt.Before(since) && !task.UsedAt.After(now)
	}
	byRoute := map[teamRoute]*usage{}
	var ranked []*usage
	for _, task := range tasks {
		route := task.route()
		if !recent(task) || len(catalog[route]) == 0 {
			continue
		}
		use := byRoute[route]
		if use == nil {
			use = &usage{route: route}
			byRoute[route] = use
			ranked = append(ranked, use)
		}
		use.count++
		if use.latest.Before(task.UsedAt) {
			use.latest = task.UsedAt
		}
	}
	slices.SortStableFunc(ranked, func(a, b *usage) int {
		return cmp.Or(cmp.Compare(b.count, a.count), b.latest.Compare(a.latest))
	})
	var targets []roleidentity.TeamTarget
	ids := map[teamRoute]string{}
	options := map[string]teamTargetOption{}
	for _, use := range ranked {
		route := use.route
		for _, option := range catalog[route] {
			if !r.validTeamOption(ctx, settings, option) {
				continue
			}
			id := fmt.Sprintf("target-%d", len(targets)+1)
			targets = append(targets, roleidentity.TeamTarget{ID: id, Harness: route.harness, Model: route.DispatchModel})
			ids[route], options[id] = id, option
			break
		}
	}

	// Repeated wording is one excerpt. Keep the most recent confirmed
	// attribution even if another source supplied the same text first.
	var evidence []roleidentity.TaskEvidence
	seen := map[string]int{}
	latest := map[string]time.Time{}
	for _, task := range tasks {
		target := ""
		if recent(task) {
			target = ids[task.route()]
		}
		index, exists := seen[task.Text]
		if exists {
			if target == "" || !task.UsedAt.After(latest[task.Text]) {
				continue
			}
		} else {
			index = len(evidence)
			seen[task.Text] = index
			evidence = append(evidence, roleidentity.TaskEvidence{})
		}
		evidence[index] = roleidentity.TaskEvidence{ID: fmt.Sprintf("task-%d", index+1), Harness: task.harness, Text: task.Text, Target: target}
		if target != "" {
			latest[task.Text] = task.UsedAt
		}
	}
	return evidence, targets, options
}

func (r *Runtime) nativeTaskEvidence(ctx context.Context, settings model.Settings) ([]sampledTeamTask, []string, error) {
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
		tasks []plugin.NativeTask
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
	var evidence []sampledTeamTask
	var failed []string
	for _, id := range ids {
		result := bySource[id]
		if result.err != nil {
			failed = append(failed, id)
		}
		for _, task := range result.tasks[:min(len(result.tasks), plugin.NativeHistorySessions*plugin.NativeHistoryTasksPerSession)] {
			if task.Text = plugin.NativeTaskExcerpt(task.Text); task.Text != "" {
				evidence = append(evidence, sampledTeamTask{harness: id, NativeTask: task})
			}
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
