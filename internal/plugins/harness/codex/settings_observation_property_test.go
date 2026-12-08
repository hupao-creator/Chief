package codex

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-CODEX-SETTINGS-OBSERVATION: with a stable source, a settings decision uses at most one strict
// observation and propagates failures only for the facts it requires. The cache freshness property covers later reads.
func TestSettingsObservationProperties(t *testing.T) {
	rapidcheck.Check(t, func(rt *rapid.T) {
		op := rapid.SampledFrom([]string{"resolve", "edit-permissions", "initial", "pinned"}).Draw(rt, "operation")
		mode := rapid.SampledFrom([]string{"approve-for-me", "full-access"}).Draw(rt, "permission")
		fault := rapid.SampledFrom([]string{"none", "models", "configuration", "reviewer", "reviewer-forbidden"}).Draw(rt, "native fact")
		review := mode == "approve-for-me"
		models := op != "edit-permissions"
		needed := map[string]bool{"models": models, "configuration": op == "initial" || review, "reviewer": review, "reviewer-forbidden": review}
		nativeErr := errors.New("native " + fault + " unavailable")
		entry := catalogEntry{autoReview: true, models: []Map{{"value": "test-model", "thinking": Map{"kind": "fixed"}}}}
		var partial error
		switch fault {
		case "models":
			entry.models, entry.modelsError, partial = nil, nativeErr, errIncompleteCatalog
		case "configuration":
			entry.configurationError, partial = nativeErr, errIncompleteCatalog
		case "reviewer":
			entry.autoReviewError, partial = nativeErr, errIncompleteCatalog
		case "reviewer-forbidden":
			entry.autoReview = false
		}

		var actual error
		var observations int
		synctest.Test(t, func(t *testing.T) {
			ctx := context.Background()
			api := &SettingsAPI{catalog: &Catalog{}}
			defer api.catalog.Close()
			api.catalog.source = func(_ context.Context, _, _ string, routing bool) (catalogSource, error) {
				observations++
				if routing {
					return catalogSource{}, errors.New("settings consumed routing discovery")
				}
				return catalogSource{identity: "fixture"}, nil
			}
			const cwd = "/fixture"
			gate := make(chan struct{})
			// Supply a live acquisition to this reader via the normal strict cache.
			// An incomplete result is delivered to readers and earns no cache TTL.
			go api.catalog.reads.Get(ctx, "codex.settings", codexClientName+"\x00\x00"+cwd+"\x00fixture", false, time.Minute, time.Minute,
				func(context.Context) (catalogEntry, error) { <-gate; return entry, partial })
			synctest.Wait()
			go func() {
				thread := Map{"permissionMode": mode, "model": "test-model", "serviceTier": "default"}
				raw, _ := json.Marshal(thread)
				switch op {
				case "resolve":
					_, actual = api.ResolveThread(ctx, plugin.ResolveSettingsRequest{Cwd: cwd, Merged: raw})
				case "edit-permissions":
					edit, _ := json.Marshal(Map{"permissionMode": mode})
					_, actual = api.ApplyThreadUpdate(ctx, plugin.UpdateSettingsRequest{Cwd: cwd, Current: raw, Update: edit})
				default:
					pinned, _ := json.Marshal(Map{"useDefaultThreadSettings": false, "threadSettings": thread})
					_, actual = api.SnapshotExecution(ctx, plugin.SettingsRequest{Cwd: cwd, Settings: pinned}, op == "initial")
				}
			}()
			synctest.Wait()
			close(gate)
			synctest.Wait()
		})
		wantObservations := 0
		if models || review {
			wantObservations = 1
		}
		if observations != wantObservations {
			rt.Fatalf("%s %s %s observed %d native sources, want %d", op, mode, fault, observations, wantObservations)
		}
		if needed[fault] {
			if fault == "reviewer-forbidden" {
				if actual == nil || !strings.Contains(actual.Error(), "approve-for-me is unavailable") {
					rt.Fatalf("missing reviewer denial: %v", actual)
				}
			} else if !errors.Is(actual, nativeErr) {
				rt.Fatalf("wanted %s error, got %v", fault, actual)
			}
		} else if actual != nil {
			rt.Fatalf("irrelevant %s fault rejected %s: %v", fault, op, actual)
		}
	})
}
