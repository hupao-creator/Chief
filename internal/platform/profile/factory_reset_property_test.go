package profile

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-PROFILE-RESET-PREVIEWS: README.md#factory-reset
// An interrupted atomic preview write leaves only the writer's own temp name.
// Generate that residue alongside valid previews and unknown entries so reset
// selects its namespace without accepting user or foreign work.
func TestFactoryResetPreviewPathsProperties(t *testing.T) {
	rapidcheck.Check(t, func(rt *rapid.T) {
		rootDir := t.TempDir()
		digest := rapid.StringMatching("[0-9a-f]{64}").Draw(rt, "digest")
		uuid := rapid.StringMatching("[0-9A-F]{8}-[0-9A-F]{4}-4[0-9A-F]{3}-[89AB][0-9A-F]{3}-[0-9A-F]{12}").Draw(rt, "uuid")
		extra := rapid.SampledFrom([]string{"none", "writer-temp", "unknown-file", "unknown-directory", "temp-symlink"}).Draw(rt, "extra")
		previews := filepath.Join(rootDir, "client-drafts", digest+".previews")
		if err := os.MkdirAll(previews, 0o700); err != nil {
			rt.Fatal(err)
		}
		preview := filepath.Join(previews, digest+".preview")
		if err := os.WriteFile(preview, []byte("preview"), 0o600); err != nil {
			rt.Fatal(err)
		}
		temp := filepath.Join(previews, "."+uuid+".tmp")
		switch extra {
		case "writer-temp":
			if err := os.WriteFile(temp, []byte("interrupted"), 0o600); err != nil {
				rt.Fatal(err)
			}
		case "unknown-file":
			if err := os.WriteFile(filepath.Join(previews, "notes.txt"), []byte("user"), 0o600); err != nil {
				rt.Fatal(err)
			}
		case "unknown-directory":
			if err := os.Mkdir(filepath.Join(previews, "nested"), 0o700); err != nil {
				rt.Fatal(err)
			}
		case "temp-symlink":
			if err := os.Symlink(preview, temp); err != nil {
				rt.Fatal(err)
			}
		}
		root, err := os.OpenRoot(rootDir)
		if err != nil {
			rt.Fatal(err)
		}
		defer root.Close()
		paths, err := resetPaths(root, "mokusei-go-state-v1")
		wantErr := extra == "unknown-file" || extra == "unknown-directory" || extra == "temp-symlink"
		if wantErr {
			if err == nil {
				rt.Fatalf("%s did not stop reset: %v", extra, paths)
			}
			return
		}
		if err != nil {
			rt.Fatal(err)
		}
		selected := make(map[string]bool, len(paths))
		for _, path := range paths {
			selected[path.path] = true
		}
		if !selected[filepath.Join("client-drafts", digest+".previews")] {
			rt.Fatalf("preview directory was not selected: %v", selected)
		}
		if !selected[filepath.Join("client-drafts", digest+".previews", digest+".preview")] {
			rt.Fatalf("preview file was not selected: %v", selected)
		}
		if extra == "writer-temp" && !selected[filepath.Join("client-drafts", digest+".previews", "."+uuid+".tmp")] {
			rt.Fatalf("writer temp residue was not selected: %v", selected)
		}
	})
}
