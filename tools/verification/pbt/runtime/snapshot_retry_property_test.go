package runtime_test

import (
	"bytes"
	"context"
	"encoding/json"
	"path/filepath"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

type snapshotPeer struct {
	harness
	owner plugin.OpenContext
}

func (p *snapshotPeer) Open(ctx context.Context, open plugin.OpenContext) (plugin.Handle, error) {
	p.owner = open
	return &handle{ctx: ctx, open: open}, nil
}

func TestSessionSnapshotRetryProperties(t *testing.T) {
	rapidcheck.Check(t, func(rt *rapid.T) {
		private := rapid.Bool().Draw(rt, "private-session")
		messages := rapid.SliceOfN(rapid.SampledFrom([]string{"a", "abc", "同一投影", "🚀"}), 1, 7).Draw(rt, "messages")
		retries := rapid.IntRange(1, 5).Draw(rt, "retries")
		outcome := rapid.SampledFrom([]string{"completed", "failed", "interrupted"}).Draw(rt, "terminal")

		root := t.TempDir()
		ctx := context.Background()
		db, err := store.Open(filepath.Join(root, "state.sqlite"))
		if err != nil {
			rt.Fatal(err)
		}
		defer db.Close()
		peer := &snapshotPeer{}
		r, err := core.New(ctx, core.Config{Store: db, DataDir: root, DefaultCwd: root, Harnesses: map[string]plugin.Harness{"fixture": peer}})
		if err != nil {
			rt.Fatal(err)
		}
		defer r.Close(ctx)
		var closeOwner func() error
		if private {
			closeOwner = openSnapshotPrivateSession(rt, ctx, r, db, root)
		} else {
			task, err := create(r)
			if err != nil {
				rt.Fatal(err)
			}
			closeOwner = func() error { return r.CloseMokuThread(ctx, task.Record.ID) }
		}
		session := peer.owner.SessionState
		var snapshot state
		if err := json.Unmarshal(session.Read(), &snapshot); err != nil {
			rt.Fatal(err)
		}
		write := func(advance bool) {
			rt.Helper()
			data := raw(snapshot)
			before := db.Snapshot().Revision()
			if err := session.Commit(ctx, data); err != nil {
				rt.Fatal(err)
			}
			want := before
			if advance {
				want++
			}
			if db.Snapshot().Revision() != want {
				rt.Fatalf("expected advance=%v for session snapshot", advance)
			}
			if !bytes.Equal(session.Read(), data) {
				rt.Fatal("acknowledged snapshot differs from the stored bytes")
			}
		}
		for _, message := range messages {
			for range retries {
				write(false)
			}
			// Transcript edits can carry an unchanged public observation.
			snapshot.Messages = append(snapshot.Messages, message)
			write(true)
		}
		execution := snapshot.Observation.LatestExecution
		finished := execution.StartedAt + 1
		execution.Status, execution.FinishedAt = outcome, &finished
		write(true)
		write(false)
		terminal := raw(snapshot)
		finished++
		revision := db.Snapshot().Revision()
		if err := session.Commit(ctx, raw(snapshot)); err == nil || db.Snapshot().Revision() != revision {
			rt.Fatal("live owner replaced a durable terminal")
		}
		if err := closeOwner(); err != nil {
			rt.Fatal(err)
		}
		revision = db.Snapshot().Revision()
		if err := session.Commit(ctx, terminal); err == nil || db.Snapshot().Revision() != revision {
			rt.Fatal("revoked owner acknowledged an exact retry")
		}
	})
}

// Open a persisted idle private session and admit its first execution through
// the background capability. The fixture chooses its owner and saved settings.
func openSnapshotPrivateSession(t *rapid.T, ctx context.Context, r *core.Runtime, db *store.Store, root string) func() error {
	t.Helper()
	owner := plugin.BackgroundAgentRef{PluginID: "fixture", AgentID: "writer", Binding: plugin.ScopeBinding{Kind: plugin.GlobalScope}}
	ref := plugin.PrivateSessionRef{Owner: owner, SessionKey: "fixture", SessionID: "private"}
	saved := plugin.PrivateSessionSnapshot{Ref: ref, Record: model.SessionRecord{
		ID: ref.SessionID, HarnessID: "fixture", Cwd: root, SessionState: raw(nil), Settings: raw(map[string]any{}),
	}}
	_, err := db.Update(ctx, func(tx *store.Tx) error {
		const key = "private-session:writer:fixture"
		if err := tx.Put(key, saved); err != nil {
			return err
		}
		return tx.Put("private-session-index:"+ref.SessionID, key)
	})
	if err != nil {
		t.Fatal(err)
	}
	sessions, err := plugin.Require[plugin.BackgroundSessionsCapability](r.BackgroundCapabilities(owner, ""), plugin.BackgroundSessionsCapabilityKey)
	if err != nil {
		t.Fatal(err)
	}
	h, err := sessions.Open(ctx, plugin.OpenSessionRequest{SessionKey: ref.SessionKey})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := h.Send(ctx, model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: "hello"}}}, nil, nil); err != nil {
		t.Fatal(err)
	}
	return h.Close
}
