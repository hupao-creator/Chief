package runtime_test

import (
	"context"
	"encoding/json"
	"fmt"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-TASK-ORCHESTRATION crosses public settings admission, injected tool calls,
// native selector encoding and durable Thread creation in one profile.
func TestTaskOrchestrationProperties(t *testing.T) {
	rapidcheck.Check(t, func(t *rapid.T) {
		ctx := context.Background()
		f := newDispatchFixture(t, ctx, false)
		modelID := fmt.Sprintf("review-model-%d", rapid.Uint32().Draw(t, "model"))
		provider := rapid.SampledFrom([]string{"local", "hosted"}).Draw(t, "provider")
		effort := rapid.SampledFrom([]string{"high", "low"}).Draw(t, "effort")
		options := func(source, modelID string) map[string]any {
			return map[string]any{"provider": source, "model": modelID, "variant": "native-" + effort, "thinking": map[string]string{"mode": "effort", "effort": effort}}
		}
		role := model.TaskRole{ID: "review", HarnessID: "opencode", WhenToUse: "ROUTE-ONLY",
			Options: raw(options(provider, modelID))}
		legacyInstructions := fmt.Sprintf("ROLE-INSTRUCTION-%d", rapid.Uint32().Draw(t, "instruction"))
		legacyShape := rapid.Bool().Draw(t, "legacy-role-shape")
		save := func(edit func(*model.MokuSettings)) {
			t.Helper()
			settings, revision, err := f.runtime.Settings()
			if err != nil {
				t.Fatal(err)
			}
			edit(&settings.Moku)
			draft, err := model.DecodeObject(raw(settings))
			if err != nil {
				t.Fatal(err)
			}
			if legacyShape && len(settings.Moku.TaskRoles) > 0 {
				role := draft["moku"].(model.Object)["taskRoles"].([]any)[0].(model.Object)
				role["instructions"] = legacyInstructions
				role["name"] = "Review"
			}
			result, err := f.runtime.Invoke(ctx, "app:update-settings", []json.RawMessage{raw(map[string]any{"settings": draft, "expectedSettingsRevision": revision})})
			if err != nil || result.(core.SettingsResult).Status != "saved" {
				t.Fatalf("settings save failed: %v (%v)", err, result)
			}
		}
		invalid, initialRevision, err := f.runtime.Settings()
		if err != nil {
			t.Fatal(err)
		}
		invalid.Moku.ModelAllowlists = map[string][]model.DispatchModel{"opencode": {{Model: modelID}}}
		if _, err = f.runtime.Invoke(ctx, "app:update-settings", []json.RawMessage{raw(map[string]any{"settings": invalid, "expectedSettingsRevision": initialRevision})}); err == nil {
			t.Fatal("accepted OpenCode model allowlist without a provider")
		}
		unchanged, currentRevision, err := f.runtime.Settings()
		if err != nil || currentRevision != initialRevision || len(unchanged.Moku.ModelAllowlists) != 0 {
			t.Fatalf("invalid OpenCode allowlist changed saved settings: %v", err)
		}
		save(func(s *model.MokuSettings) {
			s.HostHarnessPreference = "fixture"
			s.TargetHarnessIDs = []string{"opencode"}
			s.TaskRoles = []model.TaskRole{role}
			s.ModelAllowlists = map[string][]model.DispatchModel{"opencode": {{Provider: provider, Model: modelID}}}
		})
		// A previously distributed client can submit its complete, older settings shape.
		save(func(s *model.MokuSettings) { s.TaskRoles = nil; s.ModelAllowlists = nil })
		saved, _, err := f.runtime.Settings()
		if err != nil || len(saved.Moku.TaskRoles) != 1 || saved.Moku.TaskRoles[0].ID != role.ID ||
			len(saved.Moku.ModelAllowlists["opencode"]) != 1 || saved.Moku.ModelAllowlists["opencode"][0].Provider != provider {
			t.Fatalf("legacy save changed role or policy: %+v %v", saved.Moku, err)
		}
		wantLabel := role.WhenToUse
		if legacyShape {
			wantLabel = "Review"
		}
		if got := saved.Moku.TaskRoles[0].DisplayName(); got != wantLabel {
			t.Fatalf("role label %q, want %q", got, wantLabel)
		}
		input := model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: "delegate"}}}
		c, tool := openChiefTool(t, ctx, f.runtime, f.root, f.harnesses, &f.peer.injectedToolPeer, input, "create_thread")
		defer c.Stop(ctx)
		if legacyShape {
			// Simulate a profile whose role was last written by the previous
			// contract. Dispatch must ignore it even before another settings save.
			_, err := f.db.Update(ctx, func(tx *store.Tx) error {
				var draft model.Object
				if _, err := tx.Get("settings", &draft); err != nil {
					return err
				}
				draft["moku"].(model.Object)["taskRoles"].([]any)[0].(model.Object)["instructions"] = legacyInstructions
				return tx.Put("settings", draft)
			})
			if err != nil {
				t.Fatal(err)
			}
		}
		const prompt = "TASK-PAYLOAD"
		dispatch := func(key string, args map[string]any, accepted bool) {
			t.Helper()
			args["prompt"], args["cwd"], args["worktree"] = prompt, f.root, false
			before, err := f.runtime.Threads()
			if err != nil {
				t.Fatal(err)
			}
			sends := f.target.sends
			_, dispatchErr := tool.Execute(ctx, plugin.ToolCall{DeliveryKey: key, Arguments: raw(args)})
			after, err := f.runtime.Threads()
			if err != nil {
				t.Fatal(err)
			}
			delta := 0
			if accepted {
				delta = 1
			}
			if (dispatchErr == nil) != accepted || f.target.sends != sends+delta || len(after) != len(before)+delta {
				t.Fatalf("%s: sends %d→%d, threads %d→%d, error %v", key, sends, f.target.sends, len(before), len(after), dispatchErr)
			}
		}
		target := func(source, id string) map[string]any {
			return map[string]any{"target": map[string]any{"opencode": options(source, id)}}
		}
		dispatch("role-choice", map[string]any{"roleId": role.ID}, true)
		var applied struct{ Provider, Model, Variant string }
		if err := json.Unmarshal(f.target.settings, &applied); err != nil || applied.Provider != provider || applied.Model != modelID || applied.Variant != "native-"+effort {
			t.Fatalf("wrong native selection: %s", f.target.settings)
		}
		parts := f.target.input.Parts
		if len(parts) != 1 || parts[0].Text != prompt {
			t.Fatalf("unexpected native role input: %+v", parts)
		}
		dispatch("other-provider", target(provider+"-other", modelID), false)
		dispatch("other-model", target(provider, modelID+"-other"), false)
		mixed := target(provider, modelID)
		mixed["roleId"] = role.ID
		dispatch("conflicting-selection", mixed, false)

		// Tightening a policy while the native coordinator still holds its tool
		// prevents new actions through either the old role or explicit target.
		save(func(s *model.MokuSettings) { s.ModelAllowlists["opencode"] = []model.DispatchModel{} })
		dispatch("now-excluded-role", map[string]any{"roleId": role.ID}, false)
		dispatch("now-excluded-model", target(provider, modelID), false)
		beforeManual := f.target.sends
		if _, err := f.runtime.CreateThread(ctx, core.CreateThreadRequest{HarnessID: "opencode", Input: input, Cwd: f.root, Settings: f.target.settings}); err == nil || f.target.sends != beforeManual {
			t.Fatalf("direct creation bypassed the empty allowlist: %v", err)
		}
		save(func(s *model.MokuSettings) {
			s.TaskRoles = []model.TaskRole{}
			s.ModelAllowlists = map[string][]model.DispatchModel{}
		})
		dispatch("deleted-role", map[string]any{"roleId": role.ID}, false)
		dispatch("unrestricted-again", target(provider+"-other", modelID), true)
	})
}
