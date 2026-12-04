// These properties exercise the shipped CLI, its authenticated HTTP transport and
// the workspace voice controller. Only the external CLI and media devices are peers.
package headless_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

const firstThread = "10000000-0000-4000-8000-000000000001"
const secondThread = "10000000-0000-4000-8000-000000000002"

type edit struct {
	Field string `json:"field"`
	Value int    `json:"value"`
}

func edits(t *rapid.T, fields []string, min, max int, name string) []edit {
	action := rapid.Custom(func(t *rapid.T) edit {
		return edit{rapid.SampledFrom(fields).Draw(t, "field"), rapid.IntRange(0, 3).Draw(t, "value")}
	})
	return rapid.SliceOfN(action, min, max).Draw(t, name)
}

var settingsFields = []string{"routing", "targets", "ordinary", "native-default", "chief", "roles", "allowlist", "tag", "report", "plugin", "extension", "invalid", "repeat", "race"}

func TestHeadlessSettingsProperties(t *testing.T) {
	runProperty(t, "settings", func(t *rapid.T) any {
		return map[string]any{
			"before":  edits(t, settingsFields, 1, 6, "before-execution"),
			"active":  edits(t, settingsFields, 1, 8, "during-execution"),
			"after":   edits(t, settingsFields, 1, 6, "after-reopen"),
			"thread":  rapid.Bool().Draw(t, "select-second-thread"),
			"variant": rapid.IntRange(0, 3).Draw(t, "initial-choices"),
		}
	})
}

func TestHeadlessVoiceProperties(t *testing.T) {
	runProperty(t, "voice", func(t *rapid.T) any {
		clicks := rapid.SampledFrom([]string{"toggle", "mute", "unmute", "start"})
		return map[string]any{
			"clicks":         rapid.SliceOfN(clicks, 1, 12).Draw(t, "clicks-during-mute"),
			"drain":          rapid.SliceOfN(rapid.SampledFrom([]string{"start", "stop", "toggle"}), 1, 8).Draw(t, "clicks-during-close"),
			"edits":          edits(t, []string{"routing", "targets", "chief", "ordinary", "report", "tag", "plugin"}, 3, 3, "connecting-listening-stopping"),
			"thread":         rapid.Bool().Draw(t, "select-second-thread"),
			"alternateScope": rapid.Bool().Draw(t, "use-both-ordinary-scopes"),
			"cancelAt":       rapid.SampledFrom([]string{"none", "offer", "answer"}).Draw(t, "first-call-cancellation"),
			"variant":        rapid.IntRange(0, 3).Draw(t, "choices"),
		}
	})
}

func TestHeadlessThreadSettingsProperties(t *testing.T) {
	runProperty(t, "thread", func(t *rapid.T) any {
		return map[string]any{
			"thread":   rapid.Bool().Draw(t, "select-second-thread"),
			"modes":    rapid.SliceOfN(rapid.SampledFrom([]string{"plan", "manual", "acceptEdits"}), 1, 4).Draw(t, "edits"),
			"explicit": rapid.Bool().Draw(t, "explicit-global-defaults"),
		}
	})
}

func TestHeadlessTerminalAdmissionProperties(t *testing.T) {
	runProperty(t, "terminal", func(t *rapid.T) any {
		return map[string]any{
			"timing": rapid.SampledFrom([]string{"after", "before", "prewrite", "concurrent"}).Draw(t, "typed-input-versus-notice-result"),
			"thread": rapid.Bool().Draw(t, "select-second-thread"),
		}
	})
}

func TestHeadlessCapturedSettingsProperties(t *testing.T) {
	runProperty(t, "capture", func(t *rapid.T) any {
		return map[string]any{
			"reopen":      rapid.Bool().Draw(t, "reopen-after-capture"),
			"reverseKeys": rapid.Bool().Draw(t, "reorder-draft"),
			"reads":       rapid.IntRange(1, 4).Draw(t, "presentations"),
		}
	})
}

func TestHeadlessOutputLocaleProperties(t *testing.T) {
	runProperty(t, "locale", func(t *rapid.T) any {
		return map[string]any{
			"edits":  rapid.SliceOfN(rapid.SampledFrom([]string{"en-US", "zh-CN"}), 1, 4).Draw(t, "locale-before-next-batch"),
			"thread": rapid.Bool().Draw(t, "scope"),
		}
	})
}

func runProperty(t *testing.T, kind string, generate func(*rapid.T) any) {
	t.Helper()
	build := t.TempDir()
	goBin := filepath.Join(runtime.GOROOT(), "bin", "go")
	cmd := exec.Command(goBin, "build", "-o", filepath.Join(build, "chief-runtime"), "./cmd/chief-runtime")
	cmd.Dir = "../../../.."
	if log, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("build chief-runtime: %v\n%s", err, log)
	}
	if kind == "voice" || kind == "locale" {
		if log, err := exec.Command("python3", "fixture/build_native.py", build, kind).CombinedOutput(); err != nil {
			t.Fatalf("build native property driver: %v\n%s", err, log)
		}
	}
	rapidcheck.Check(t, func(rt *rapid.T) {
		plan, err := json.Marshal(generate(rt))
		if err != nil {
			rt.Fatal(err)
		}
		work, err := os.MkdirTemp("", "pbt-headless-")
		if err != nil {
			rt.Fatal(err)
		}
		defer os.RemoveAll(work)
		work, err = filepath.EvalSymlinks(work)
		if err != nil {
			rt.Fatal(err)
		}
		if err := seedProfile(work, kind == "capture"); err != nil {
			rt.Fatal(err)
		}
		ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
		defer cancel()
		cmd := exec.CommandContext(ctx, "python3", "fixture/scenario.py", kind, build, work, firstThread, secondThread)
		// Let the scenario release its peers and reap the foreground daemon on timeout.
		cmd.Cancel = func() error { return cmd.Process.Signal(os.Interrupt) }
		cmd.WaitDelay = 16 * time.Second
		cmd.Stdin = bytes.NewReader(plan)
		output, err := cmd.CombinedOutput()
		if err != nil {
			rt.Fatalf("%s trace %s: %v\n%s", kind, plan, err, output)
		}
		t.Logf("%s trace %s %s", kind, plan, output)
	})
}

// A saved offline profile lets us reopen two independent ordinary threads
// without asking a model to dispatch them. Nothing writes SQLite after launch.
func seedProfile(work string, cold bool) (err error) {
	db, err := store.Open(filepath.Join(work, "profile", "chief-go-state-v1", "state.sqlite"))
	if err != nil {
		return err
	}
	defer func() { err = errors.Join(err, db.Close()) }()
	s := model.DefaultSettings([]string{"agy", "claude", "codex", "opencode", "pi"})
	for _, id := range []string{"claude", "codex", "opencode", "pi"} {
		s.Harnesses[id] = json.RawMessage(`{"threadSettings":{}}`)
	}
	s.Moku.TargetHarnessIDs = []string{"claude"}
	s.Moku.HostHarnessPreference = "claude"
	if !cold {
		// Encoding of a pinned profile after public app:update-settings.
		s.Moku.ExecutionHarnesses["claude"] = json.RawMessage(`{"useDefaultThreadSettings":false,"threadSettings":{"effort":"medium","model":"cedar","permissionMode":"auto"}}`)
	}
	s.PluginEnabled = map[string]bool{"context:artificial-analysis": false}
	_, err = db.Update(context.Background(), func(tx *store.Tx) error {
		if err := tx.Put("settings", s); err != nil {
			return err
		}
		if err := tx.Put("settings-revision", 1); err != nil {
			return err
		}
		if cold {
			return nil
		}
		ids := []string{firstThread, secondThread}
		for i, id := range ids {
			cwd := filepath.Join(work, id, "project")
			if err := os.MkdirAll(cwd, 0700); err != nil {
				return err
			}
			settings := json.RawMessage(`{"executablePath":"claude","model":"cedar","effort":"medium","permissionMode":"auto","thinking":{"mode":"effort","effort":"medium"}}`)
			if id == secondThread {
				settings = json.RawMessage(`{"executablePath":"claude","model":"maple","effort":"high","permissionMode":"auto","thinking":{"mode":"effort","effort":"high"}}`)
			}
			record := model.ThreadRecord{SessionRecord: model.SessionRecord{
				ID: id, Cwd: cwd, HarnessID: "claude", SessionState: json.RawMessage("null"),
				Settings:  settings,
				CreatedAt: int64(i + 1), UpdatedAt: int64(i + 1),
			}, Title: "Fixture", Tags: []string{}, TagEmojis: map[string]string{}}
			if err := tx.Put("thread:"+id, record); err != nil {
				return err
			}
		}
		return tx.SetOrder("threads", ids)
	})
	return err
}
