// Measure Moku listing on the long-history Codex fixture.
package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/plugins/harness/codex"
)

type offline struct{ plugin.Harness }

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func main() {
	list := flag.Bool("moku-list", false, "measure Moku listing on the long-history fixture")
	flag.Parse()
	if !*list {
		flag.Usage()
		os.Exit(2)
	}
	const epoch = 1700000000000
	ctx := context.Background()
	root, err := os.MkdirTemp("", "chief-moku-list-")
	must(err)
	defer os.RemoveAll(root)
	cwd := filepath.Join(root, "project")
	must(os.Mkdir(cwd, 0700))
	db, err := store.Open(filepath.Join(root, "state.sqlite"))
	must(err)
	defer func() { must(db.Close()) }()

	state := codex.EmptyState(epoch)
	for i := range 16 {
		id := fmt.Sprintf("past-%02d", i)
		at := int64(epoch + 4*i + 1)
		input := codex.Map{"parts": []any{codex.Map{"kind": "text", "text": "Review " + id}}}
		state = codex.StageExecution(state, id, input, at, nil)
		reply := strings.Repeat("Review "+id+" and confirm the saved result. ", 256)
		state = codex.ReduceEvent(state, id, codex.Map{"type": "text-final", "itemId": id, "at": at + 1, "text": reply})
		state = codex.ReduceEvent(state, id, codex.Map{"type": "done", "outcome": "completed", "at": at + 2})
	}
	encoded, err := json.Marshal(state)
	must(err)
	harness := codex.New(plugin.HostContext{})
	observation, err := harness.SessionState().Project(encoded)
	must(err)
	ids := make([]string, 256)
	_, err = db.Update(ctx, func(tx *store.Tx) error {
		for i := range ids {
			id := fmt.Sprintf("t-%04d", i)
			ids[i] = id
			thread := model.ThreadRecord{Title: "Fixture", Tags: []string{}, TagEmojis: map[string]string{},
				SessionRecord: model.SessionRecord{ID: id, HarnessID: "codex", SessionState: encoded,
					Observation: observation, CreatedAt: epoch, UpdatedAt: epoch, Cwd: cwd, Settings: json.RawMessage("{}")}}
			if err := tx.Put("thread:"+id, thread); err != nil {
				return err
			}
		}
		return tx.SetOrder("threads", ids)
	})
	must(err)
	rt, err := core.New(ctx, core.Config{Store: db, DataDir: filepath.Join(root, "profile"), DefaultCwd: cwd,
		Harnesses: map[string]plugin.Harness{"codex": offline{harness}}})
	must(err)
	defer func() { must(rt.Close(ctx)) }()
	checkMokuList(ctx, rt, db, ids)
}
