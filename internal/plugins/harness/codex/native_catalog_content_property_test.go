package codex

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-CODEX-CATALOG-CONTENT: a compatible native write always supplies its
// file timestamp. Its model-content signal also covers changes to advertised
// capabilities when the model identifier is unchanged.
func TestNativeCatalogContentProperties(t *testing.T) {
	rapidcheck.Check(t, func(rt *rapid.T) {
		home := t.TempDir()
		path := filepath.Join(home, "models_cache.json")
		const version = "codex-cli 0.156.0"
		change := rapid.SampledFrom([]string{
			"same bytes", "file timestamp", "fetched_at", "etag", "model", "capability", "foreign writer", "invalid date",
		}).Draw(rt, "write")
		slug := rapid.StringMatching(`[a-z][a-z0-9-]{0,16}`).Draw(rt, "slug")
		model := Map{"slug": slug, "supported_reasoning_levels": []Map{{"effort": "low", "description": "Low"}}}
		doc := Map{"client_version": "0.156.0", "fetched_at": "2000-01-01T00:00:00Z", "etag": "A", "models": []Map{model}}
		baseTime := time.Unix(1_000_000_000, 0)
		write := func(at time.Time, touchOnly bool) {
			if !touchOnly {
				raw, err := json.Marshal(doc)
				if err != nil {
					rt.Fatal(err)
				}
				if err := os.WriteFile(path, raw, 0600); err != nil {
					rt.Fatal(err)
				}
			}
			if err := os.Chtimes(path, at, at); err != nil {
				rt.Fatal(err)
			}
		}
		write(baseTime, false)
		first := matchingNativeCatalogStamp(home, version)
		switch change {
		case "fetched_at":
			doc["fetched_at"] = "2000-01-02T00:00:00Z"
		case "etag":
			doc["etag"] = "B"
		case "model":
			model["slug"] = slug + "-b"
		case "capability":
			model["supported_reasoning_levels"] = []Map{{"effort": "low", "description": "Low"}, {"effort": "high", "description": "High"}}
		case "foreign writer":
			doc["client_version"] = "0.157.0"
		case "invalid date":
			doc["fetched_at"] = "invalid"
		}
		nextTime := baseTime.Add(time.Second)
		write(nextTime, change == "file timestamp")
		next := matchingNativeCatalogStamp(home, version)
		if !first.modifiedAt.Equal(baseTime) {
			rt.Fatalf("compatible baseline has file time %v, want %v", first.modifiedAt, baseTime)
		}
		if change == "foreign writer" || change == "invalid date" {
			if !next.modifiedAt.IsZero() {
				rt.Fatalf("%s supplied an invalidation timestamp", change)
			}
			return
		}
		if !next.modifiedAt.Equal(nextTime) || (next.models != first.models) != (change == "model" || change == "capability") {
			rt.Fatalf("%s produced time %v and model content changed=%v", change, next.modifiedAt, next.models != first.models)
		}
	})
}
