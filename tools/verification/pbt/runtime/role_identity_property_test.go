package runtime_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/plugins/harness/claude"
	"github.com/hupao-creator/Chief/internal/plugins/harness/codex"
	"github.com/hupao-creator/Chief/internal/plugins/harness/opencode"
	"github.com/hupao-creator/Chief/internal/plugins/harness/pi"
	"github.com/hupao-creator/Chief/internal/services/roleidentity"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// Only completion is scripted. The public command, profile resolution and
// settings conversion for each of the four production Chief hosts run here.
type identityPeer struct {
	plugin.Harness
	complete func(context.Context, plugin.PromptRequest) (plugin.PromptResult, error)
}

func (h *identityPeer) Complete(ctx context.Context, req plugin.PromptRequest) (plugin.PromptResult, error) {
	return h.complete(ctx, req)
}

func generatedAvatar(t *rapid.T) model.TaskRoleAvatar {
	color := fmt.Sprintf("#%06X", rapid.Uint32Range(0, 0xffffff).Draw(t, "portrait color"))
	pixel := rapid.IntRange(0, 31).Draw(t, "portrait column")
	row := strings.Repeat(".", pixel) + "1" + strings.Repeat(".", 31-pixel)
	return model.TaskRoleAvatar{Palette: []string{"#1E0D04", color}, Rows: strings.Fields(strings.Repeat(row+" ", 32))}
}

func TestRoleIdentityProperties(t *testing.T) {
	rapidcheck.Check(t, func(t *rapid.T) {
		ctx := context.Background()
		root, err := os.MkdirTemp("", "chief-role-identity-")
		if err != nil {
			t.Fatal(err)
		}
		defer os.RemoveAll(root)
		db, err := store.Open(filepath.Join(root, "state.sqlite"))
		if err != nil {
			t.Fatal(err)
		}
		defer db.Close()
		host := plugin.HostContext{Environment: func(context.Context) (map[string]string, error) {
			return nil, errors.New("property uses no external process")
		}}
		harnesses := map[string]plugin.Harness{}
		peers := map[string]*identityPeer{}
		for _, h := range []plugin.Harness{codex.New(host), claude.New(host), pi.New(host), opencode.New(host)} {
			if closer, ok := h.(plugin.Closer); ok {
				defer closer.Close()
			}
			id := h.Descriptor().ID
			peers[id] = &identityPeer{Harness: h}
			harnesses[id] = peers[id]
		}
		r, err := core.New(ctx, core.Config{Store: db, Harnesses: harnesses, DataDir: root, DefaultCwd: root})
		if err != nil {
			t.Fatal(err)
		}
		defer r.Close(ctx)
		selectors := []string{"codex", "claude", "opencode", "pi"}
		savedIndex := rapid.IntRange(0, 3).Draw(t, "saved Chief host")
		savedHost := selectors[savedIndex]
		stagedHost := selectors[(savedIndex+rapid.IntRange(1, 3).Draw(t, "staged host offset"))%4]
		modelID := fmt.Sprintf("review-model-%d", rapid.Uint32().Draw(t, "model ID"))
		effort := rapid.SampledFrom([]string{"high", "low", "medium"}).Draw(t, "reasoning")
		provider := rapid.SampledFrom([]string{"hosted", "local"}).Draw(t, "provider")
		profile := func(id, modelID string) (json.RawMessage, map[string]string) {
			fields := map[string]any{"model": modelID}
			expect := map[string]string{"model": modelID}
			switch id {
			case "claude":
				fields["effort"], expect["effort"] = effort, effort
			case "codex":
				fields["thinking"] = map[string]string{"mode": "effort", "effort": effort}
				fields["serviceTier"] = "priority"
				expect["effort"], expect["serviceTier"] = effort, "priority"
			case "pi":
				fields["thinkingLevel"], expect["thinkingLevel"] = effort, effort
				fields["provider"], expect["provider"] = provider, provider
			case "opencode":
				fields["variant"], expect["variant"] = "native-"+effort, "native-"+effort
				fields["provider"], expect["provider"] = provider, provider
			}
			return raw(map[string]any{"useDefaultThreadSettings": false, "threadSettings": fields}), expect
		}
		pinned, savedWant := profile(savedHost, modelID)
		staged, stagedWant := profile(stagedHost, modelID+"-staged")
		policy, revision, err := r.Settings()
		if err != nil {
			t.Fatal(err)
		}
		policy.Moku.HostHarnessPreference = savedHost
		policy.Moku.ExecutionHarnesses = map[string]json.RawMessage{savedHost: pinned}
		_, err = db.Update(ctx, func(tx *store.Tx) error { return tx.Put("settings", policy) })
		if err != nil {
			t.Fatal(err)
		}
		identity := roleidentity.Identity{Name: "Release reviewer", Avatar: generatedAvatar(t)}
		lang := rapid.SampledFrom([]string{"zh", "en"}).Draw(t, "language")
		purpose := "release check " + modelID
		input := map[string]any{"whenToUse": purpose, "language": lang}
		verify := func(id string, want map[string]string, outcome string) {
			t.Helper()
			calls := 0
			scope, cancel := context.WithCancel(ctx)
			defer cancel()
			peers[id].complete = func(callCtx context.Context, req plugin.PromptRequest) (plugin.PromptResult, error) {
				calls++
				values, err := model.DecodeObject(req.Settings)
				if err != nil {
					t.Fatal(err)
				}
				for key, v := range want {
					if values[key] != v {
						t.Fatalf("Chief %s lost %s: %s", id, key, req.Settings)
					}
				}
				if len(req.Messages) != 2 || req.Messages[0].Role != "system" || req.Messages[1].Role != "user" ||
					!strings.Contains(req.Messages[0].Content, "chief-kitchen-portrait") || req.OutputFormat.Type != "json_schema" {
					t.Fatal("missing skill or schema")
				}
				var subject map[string]string
				if err := json.Unmarshal([]byte(req.Messages[1].Content), &subject); err != nil || subject["language"] != lang || subject["whenToUse"] != purpose {
					t.Fatal("wrong generation subject")
				}
				result := plugin.PromptResult{FinishReason: "stop", Output: plugin.PromptOutput{Type: "json", Value: raw(identity)}}
				switch outcome {
				case "cancel":
					cancel()
				case "incomplete":
					result.FinishReason = "other"
				case "palette", "width", "height", "empty", "name":
					invalid := identity
					invalid.Avatar.Rows = append([]string{}, identity.Avatar.Rows...)
					switch outcome {
					case "palette":
						invalid.Avatar.Rows[0] = strings.Repeat("a", 32)
					case "width":
						invalid.Avatar.Rows[0] += "."
					case "height":
						invalid.Avatar.Rows = invalid.Avatar.Rows[:31]
					case "empty":
						for i := range invalid.Avatar.Rows {
							invalid.Avatar.Rows[i] = strings.Repeat(".", 32)
						}
					case "name":
						invalid.Name = strings.Repeat("𠮷", 33)
					}
					result.Output.Value = raw(invalid)
				}
				return result, nil
			}
			result, err := r.Invoke(scope, "role:generate-identity", []json.RawMessage{raw(input)})
			peers[id].complete = nil
			if calls != 1 || (outcome == "success") != (err == nil) {
				t.Fatalf("%s/%s: %d calls, %v", id, outcome, calls, err)
			}
			if err == nil && !reflect.DeepEqual(identity, result) {
				t.Fatal("generated identity changed")
			}
			after, rev, err := r.Settings()
			if err != nil || rev != revision || !bytes.Equal(raw(after), raw(policy)) {
				t.Fatalf("generation altered settings or revision: %v", err)
			}
		}
		verify(savedHost, savedWant, "success")
		input["chiefPreference"], input["chiefProfiles"] = stagedHost, map[string]json.RawMessage{stagedHost: staged}
		verify(stagedHost, stagedWant, "success")
		verify(stagedHost, stagedWant, rapid.SampledFrom([]string{"cancel", "palette", "width", "height", "empty", "name", "incomplete"}).Draw(t, "rejected completion"))
	})
}
