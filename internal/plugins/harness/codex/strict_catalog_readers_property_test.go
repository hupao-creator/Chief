package codex

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"testing/synctest"
	"time"

	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-CODEX-CATALOG-READERS: every strict reader must obtain the settled native
// generation, including a reader whose initial source is newer than the
// cache entry or pending flight that supplies its first result.
func TestStrictCatalogReaderProperties(t *testing.T) {
	root := t.TempDir()
	peer := filepath.Join(root, "peer")
	if err := os.WriteFile(peer, []byte(strictCatalogReaderPeer), 0700); err != nil {
		t.Fatal(err)
	}
	rapidcheck.Check(t, func(rt *rapid.T) {
		origin := rapid.SampledFrom([]string{"cold", "cached", "shared"}).Draw(rt, "first result")
		kind := rapid.SampledFrom([]string{"model", "source"}).Draw(rt, "changing fact")
		changes := rapid.IntRange(0, 2).Draw(rt, "changes")
		alreadyChanged := origin != "cold" && kind == "model" && changes > 0 && rapid.Bool().Draw(rt, "reader already sees new model")
		var failure error
		synctest.Test(t, func(t *testing.T) {
			ctx := t.Context()
			catalog := NewCatalog(nil)
			defer catalog.Close()
			generation, rounds, native := 0, 0, 0
			sourceID := func(gen int) string {
				if kind == "source" {
					return fmt.Sprint("source-", gen)
				}
				return "source"
			}
			fileTime := time.Now().Add(-time.Minute)
			stamp := func(gen int) nativeCatalogStamp {
				if kind == "source" {
					gen = 0
				}
				return nativeCatalogStamp{clientVersion: "0.171.0", fetchedAt: fileTime, modifiedAt: fileTime, models: [32]byte{byte(1 + gen)}}
			}
			catalog.source = func(context.Context, string, string, bool) (catalogSource, error) {
				rounds++
				captured := generation
				changed := false
				advance := func() {
					if !changed && rounds <= changes && (!alreadyChanged || rounds > 1) {
						generation++
						changed = true
					}
				}
				return catalogSource{identity: sourceID(captured), cacheStamp: stamp(captured),
					current:      func(context.Context) (string, error) { advance(); return sourceID(generation), nil },
					currentCache: func() nativeCatalogStamp { advance(); return stamp(generation) },
					factory: func(ctx context.Context, _, _ string) (*AppServer, error) {
						native++
						return StartAppServer(ctx, LaunchOptions{Executable: peer, Cwd: root, Version: "codex-cli 0.171.0",
							Environment: []string{fmt.Sprintf("FIXTURE_MODEL=model-%d", captured)}})
					}}, nil
			}

			// Start a known native result with the original source. Wait for
			// durable blocking so the selected reader really joins the old flight.
			key := codexClientName + "\x00\x00" + root + "\x00" + sourceID(0)
			gate := make(chan struct{})
			if origin != "cold" {
				go catalog.reads.Get(ctx, key, false, time.Minute, time.Minute, func(context.Context) (catalogEntry, error) {
					<-gate
					return catalogEntry{identity: key, started: time.Now(), cacheModels: stamp(0).models, models: []Map{{"value": "model-0"}}}, nil
				})
				synctest.Wait()
				if origin == "cached" {
					close(gate)
					synctest.Wait()
				}
			}
			if alreadyChanged {
				generation++
			}
			var result catalogEntry
			var err error
			read := func() { result, err = catalog.observe(ctx, root, "", false, false) }
			if origin == "shared" {
				done := make(chan struct{})
				go func() { read(); close(done) }()
				synctest.Wait()
				close(gate)
				<-done
			} else {
				read()
			}
			wantRounds := min(1+changes, 2)
			wantNative := wantRounds
			if origin != "cold" {
				wantNative--
			}
			if rounds != wantRounds || native != wantNative {
				failure = fmt.Errorf("%s/%s changes=%d: %d source captures, %d native probes; want %d, %d", origin, kind, changes, rounds, native, wantRounds, wantNative)
				return
			}
			if changes == 2 {
				if !errors.Is(err, errCatalogSourceChanged) || len(result.models) != 0 {
					failure = fmt.Errorf("persistent drift returned %v, %v", result.models, err)
					return
				}
				read() // The third independent acquisition sees a settled source.
			}
			want := fmt.Sprintf("model-%d", changes)
			if err != nil || len(result.models) != 1 || result.models[0]["value"] != want {
				failure = fmt.Errorf("settled source returned %v, %v; want %s", result.models, err, want)
			}
		})
		if failure != nil {
			rt.Fatal(failure)
		}
	})
}

// The fixture receives Chief's JSONL requests and returns only the model tag
// captured at launch. One POSIX sh process supplies the real stdio boundary.
const strictCatalogReaderPeer = `#!/bin/sh
while IFS= read -r frame; do
	case "$frame" in *'"id":'*) id=${frame#*'"id":'}; id=${id%%,*} ;; *) continue ;; esac
	case "$frame" in
		*'"method":"model/list"'*) result='{"data":[{"model":"'"$FIXTURE_MODEL"'"}],"nextCursor":null}' ;;
		*) result='{}' ;;
	esac
	printf '{"id":%s,"result":%s}\n' "$id" "$result"
done
`
