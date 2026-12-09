package runtime_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"reflect"
	"strings"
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
		modelID := fmt.Sprintf("review-model-%d", rapid.Uint32().Draw(t, "model"))
		provider := rapid.SampledFrom([]string{"local", "hosted"}).Draw(t, "provider")
		effort := rapid.SampledFrom([]string{"high", "low"}).Draw(t, "effort")
		legacyInstructions := fmt.Sprintf("ROLE-INSTRUCTION-%d", rapid.Uint32().Draw(t, "instruction"))
		legacyShape := rapid.Bool().Draw(t, "legacy-role-shape")
		var avatar *model.TaskRoleAvatar
		if rapid.Bool().Draw(t, "has portrait") {
			portrait := generatedAvatar(t)
			avatar = &portrait
		}
		for _, preset := range []string{"fresh", "economy", "balanced", "performance", "custom", "guidance-only"} {
			checkOrchestrationProfile(t, preset, modelID, provider, effort, legacyInstructions, legacyShape, avatar)
		}
	})
}

func checkOrchestrationProfile(t *rapid.T, preset, modelID, provider, effort, legacyInstructions string, legacyShape bool, avatar *model.TaskRoleAvatar) {
	t.Helper()
	ctx := context.Background()
	f := newDispatchFixture(t, ctx, false)
	options := func(source, modelID string) map[string]any {
		return map[string]any{"provider": source, "model": modelID, "variant": "native-" + effort, "thinking": map[string]string{"mode": "effort", "effort": effort}}
	}
	role := model.TaskRole{ID: "review", HarnessID: "opencode", WhenToUse: "ROUTE-ONLY",
		Options: raw(options(provider, modelID)), Avatar: avatar}
	save := func(edit func(*model.MokuSettings), legacyClient bool) {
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
		if preset == "fresh" {
			delete(draft["moku"].(model.Object), "routingGuidance")
		}
		if legacyClient {
			draft["moku"].(model.Object)["modelAllowlists"] = map[string]any{"opencode": []any{}}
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
	save(func(s *model.MokuSettings) {
		if preset != "fresh" {
			guidance := "OLD-ROUTING-INSTRUCTION"
			s.RoutingGuidance = &guidance
			if preset != "guidance-only" {
				s.RoutingPreset = preset
			}
		}
		s.HostHarnessPreference = "fixture"
		s.TargetHarnessIDs = []string{"opencode"}
		s.TaskRoles = []model.TaskRole{role}
	}, false)
	// Full clients that omit the display-only field still retain the sprite.
	save(func(s *model.MokuSettings) { s.TaskRoles[0].Avatar = nil }, false)
	s, rev, err := f.runtime.Settings()
	if err != nil || !reflect.DeepEqual(s.Moku.TaskRoles[0].Avatar, role.Avatar) {
		t.Fatal("a full settings draft lost the portrait")
	}
	invalid := generatedAvatar(t)
	invalid.Rows[0] = strings.Repeat("f", 32)
	s.Moku.TaskRoles[0].Avatar = &invalid
	_, err = f.runtime.Invoke(ctx, "app:update-settings", []json.RawMessage{raw(map[string]any{"settings": s, "expectedSettingsRevision": rev})})
	if err == nil {
		t.Fatal("accepted invalid portrait")
	}

	// A full draft from an older client can omit roles and include its retired policy.
	save(func(s *model.MokuSettings) { s.TaskRoles = nil }, true)
	before, revision, err := f.runtime.Settings()
	if err != nil || len(before.Moku.TaskRoles) != 1 || before.Moku.TaskRoles[0].ID != role.ID {
		t.Fatalf("legacy save changed role: %+v %v", before.Moku, err)
	}
	if err := f.runtime.Close(ctx); err != nil {
		t.Fatal(err)
	}
	// Reopen a distributed profile before any current client rewrites it.
	_, err = f.db.Update(ctx, func(tx *store.Tx) error {
		var draft model.Object
		if _, err := tx.Get("settings", &draft); err != nil {
			return err
		}
		moku := draft["moku"].(model.Object)
		if _, exists := moku["modelAllowlists"]; exists {
			t.Fatal("legacy settings write persisted a retired field")
		}
		moku["modelAllowlists"] = map[string]any{"opencode": []any{map[string]string{"provider": provider, "model": "obsolete"}}}
		if legacyShape {
			moku["taskRoles"].([]any)[0].(model.Object)["instructions"] = legacyInstructions
		}
		return tx.Put("settings", draft)
	})
	if err != nil {
		t.Fatal(err)
	}
	f.runtime, err = core.New(ctx, core.Config{Store: f.db, Harnesses: f.harnesses, DefaultCwd: f.root, DataDir: f.root})
	if err != nil {
		t.Fatal(err)
	}
	defer f.runtime.Close(ctx)
	saved, reopenedRevision, err := f.runtime.Settings()
	if err != nil || reopenedRevision != revision || !bytes.Equal(raw(saved), raw(before)) {
		t.Fatalf("reopen changed settings or revision: %+v %v", saved, err)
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
	// Captured at the host boundary with Balanced selected at 7b944237.
	const balancedSHA256 = "070f0f05b98d99f18c998e218985d631d9aabdaabc6cd630b79168c1de3eb925"
	instructions := f.peer.injection.Instructions
	if len(instructions) != 1 || fmt.Sprintf("%x", sha256.Sum256([]byte(instructions[0]))) != balancedSHA256 {
		t.Fatalf("%s changed the injected Balanced prompt (%d instructions)", preset, len(instructions))
	}
	save(func(s *model.MokuSettings) {
		guidance := "Different legacy guidance"
		s.RoutingPreset, s.RoutingGuidance = "custom", &guidance
	}, false)
	if err := f.peer.injection.AdmitNewExecution(ctx); err != nil {
		t.Fatalf("legacy preference alone invalidated the prepared Chief session: %v", err)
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
	checkSelection := func(source, id string) {
		t.Helper()
		var applied struct{ Provider, Model, Variant string }
		if err := json.Unmarshal(f.target.settings, &applied); err != nil || applied.Provider != source || applied.Model != id || applied.Variant != "native-"+effort {
			t.Fatalf("wrong native selection: %s", f.target.settings)
		}
	}
	checkSelection(provider, modelID)
	parts := f.target.input.Parts
	if len(parts) != 1 || parts[0].Text != prompt {
		t.Fatalf("unexpected native role input: %+v", parts)
	}
	dispatch("other-provider", target(provider+"-other", modelID), true)
	checkSelection(provider+"-other", modelID)
	dispatch("other-model", target(provider, modelID+"-other"), true)
	checkSelection(provider, modelID+"-other")
	mixed := target(provider, modelID)
	mixed["roleId"] = role.ID
	dispatch("conflicting-selection", mixed, false)

	beforeManual := f.target.sends
	if _, err := f.runtime.CreateThread(ctx, core.CreateThreadRequest{HarnessID: "opencode", Input: input, Cwd: f.root, Settings: f.target.settings}); err != nil || f.target.sends != beforeManual+1 {
		t.Fatalf("direct creation with saved native options: %v", err)
	}
	save(func(s *model.MokuSettings) { s.TaskRoles = []model.TaskRole{} }, false)
	dispatch("deleted-role", map[string]any{"roleId": role.ID}, false)
	dispatch("explicit-without-role", target(provider+"-other", modelID), true)
	stored, ok := f.db.Snapshot().Raw("settings")
	if !ok || bytes.Contains(stored, []byte(`"modelAllowlists"`)) {
		t.Fatal("changed settings retained a retired field")
	}
}
