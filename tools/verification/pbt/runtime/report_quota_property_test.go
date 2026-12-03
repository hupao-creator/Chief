package runtime_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"testing/synctest"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/hosts/applicationhost"
	"github.com/hupao-creator/Chief/internal/platform/sqlite"
	"github.com/hupao-creator/Chief/internal/plugins/applications/report"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// The peer only acknowledges input and publishes native results. Report, the
// Application Host and Runtime own batch identity, retries and SQLite recovery.
type reportQuotaPeer struct {
	harness
	send       sync.Mutex
	delay      time.Duration
	retryAt    time.Time
	sends      []string
	profiles   []string
	executions []string
	dbPath     string
	crashPhase string
	reconciled bool
	terminal   json.RawMessage
}

type quotaObservation struct {
	state
	QuotaRetryAt int64 `json:"quotaRetryAt,omitempty"`
}

type reportQuotaState struct{ stateAdapter }

func (reportQuotaState) BackgroundRetryAt(data json.RawMessage) (int64, error) {
	var value quotaObservation
	err := json.Unmarshal(data, &value)
	return value.QuotaRetryAt, err
}
func (*reportQuotaPeer) SessionState() plugin.SessionStateAdapter { return reportQuotaState{} }

type reportQuotaSettings struct{ settings }

func (reportQuotaSettings) SnapshotExecution(_ context.Context, q plugin.SettingsRequest, _ bool) (json.RawMessage, error) {
	return q.Settings, nil
}
func (reportQuotaSettings) ResolveThread(_ context.Context, q plugin.ResolveSettingsRequest) (json.RawMessage, error) {
	return q.Merged, nil
}
func (*reportQuotaPeer) Settings() plugin.HarnessSettings { return reportQuotaSettings{} }

func (*reportQuotaPeer) Descriptor() plugin.HarnessDescriptor {
	return roleSettingsHarness{id: "fixture"}.Descriptor()
}
func (p *reportQuotaPeer) Open(ctx context.Context, q plugin.OpenContext) (plugin.Handle, error) {
	if current := q.ReadThread().Observation.LatestExecution; current != nil && current.Status == "running" && len(p.terminal) > 0 {
		if err := q.SessionState.Commit(ctx, p.terminal); err != nil {
			return nil, err
		}
		p.reconciled = true
	}
	return &reportQuotaHandle{handle: handle{ctx: ctx, open: q}, peer: p}, nil
}

// Capture a real database prefix before the runner returns from Send, so
// recovery starts at the selected commit boundary even after graceful cleanup.
func (p *reportQuotaPeer) checkpoint(phase string) error {
	if p.crashPhase != phase || len(p.sends) != 1 {
		return nil
	}
	db, err := sqlite.Open(p.dbPath, true)
	if err != nil {
		return err
	}
	err = db.Exec("VACUUM INTO ?", p.dbPath+".checkpoint")
	return errors.Join(err, db.Close())
}

type reportQuotaHandle struct {
	handle
	peer *reportQuotaPeer
}

func (h *reportQuotaHandle) Send(ctx context.Context, q plugin.SendRequest) error {
	// Admission can start steering before this execution publishes its terminal.
	// Serialize native inputs and observation commits in this peer.
	h.peer.send.Lock()
	defer h.peer.send.Unlock()
	if err := h.handle.Send(ctx, q); err != nil {
		return err
	}
	h.peer.sends = append(h.peer.sends, q.Input.Parts[0].Text)
	h.peer.executions = append(h.peer.executions, q.ExecutionID)
	h.peer.profiles = append(h.peer.profiles, string(h.open.ReadThread().Settings))
	var current quotaObservation
	if err := json.Unmarshal(h.open.SessionState.Read(), &current); err != nil {
		return err
	}
	if err := h.peer.checkpoint("running"); err != nil {
		return err
	}
	ex := current.Observation.LatestExecution
	now := time.Now()
	ex.FinishedAt = new(now.UnixMilli())
	ex.Status = "completed"
	if len(h.peer.sends) == 1 {
		ex.Status = "failed"
		ex.Error = new("Same provider message for both errors")
		if h.peer.delay > 0 {
			h.peer.retryAt = now.Add(h.peer.delay)
			current.QuotaRetryAt = h.peer.retryAt.UnixMilli()
		}
	}
	terminal := raw(current)
	if len(h.peer.sends) == 1 {
		h.peer.terminal = terminal
	}
	if err := h.open.SessionState.Commit(ctx, terminal); err != nil {
		return err
	}
	return h.peer.checkpoint("failed")
}

// PBT-REPORT-QUOTA-RECOVERY checks durable cooldown across a complete host and
// database reopen at a generated point in the retry interval.
func TestReportQuotaRecoveryProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		cooldown := time.Duration(rapid.IntRange(30, 120).Draw(t, "provider-cooldown-s")) * time.Second
		beforeRestart := time.Duration(rapid.IntRange(2, 8).Draw(t, "time-before-restart-s")) * time.Second
		ordinary := rapid.IntRange(1, 2).Draw(t, "prior-ordinary-failures")
		root := test.TempDir()
		rapid.SyncTest(t, func(t *rapid.T) {
			if err := reportQuotaDisableRecovery(root, cooldown, ordinary); err != nil {
				t.Fatal(err)
			}
		})
		for _, phase := range []string{"running", "failed", "scheduled", "transient"} {
			root := test.TempDir()
			rapid.SyncTest(t, func(t *rapid.T) {
				if err := reportQuotaRecovery(root, cooldown, beforeRestart, phase); err != nil {
					t.Fatalf("%s checkpoint: %v", phase, err)
				}
			})
		}
	})
}

func reportQuotaRecovery(root string, cooldown, beforeRestart time.Duration, crashPhase string) error {
	ctx := context.Background()
	path := filepath.Join(root, "state.sqlite")
	peer := &reportQuotaPeer{delay: cooldown, dbPath: path, crashPhase: crashPhase}
	if crashPhase == "transient" {
		peer.delay = 0
		peer.crashPhase = "scheduled"
	}
	var db *store.Store
	var runtime *core.Runtime
	stop := func() error {
		if runtime != nil {
			if err := runtime.Close(ctx); err != nil {
				return err
			}
			runtime = nil
		}
		if db != nil {
			if err := db.Close(); err != nil {
				return err
			}
			db = nil
		}
		return nil
	}
	defer stop()
	start := func() (err error) {
		db, err = store.Open(path)
		if err != nil {
			return err
		}
		runtime, err = core.New(ctx, core.Config{Store: db, Harnesses: map[string]plugin.Harness{"fixture": peer}, DataDir: root, DefaultCwd: root})
		if err != nil {
			return err
		}
		host, err := applicationhost.New(ctx, applicationhost.Config{Store: db, Applications: []plugin.Application{report.New()}, BackgroundCapabilities: runtime.BackgroundCapabilities, SnapshotCapabilities: runtime.SnapshotCapabilities, DirectoryScopes: runtime.DirectoryScopes})
		if err != nil {
			return err
		}
		if err = runtime.SetApplications(ctx, host); err != nil {
			return err
		}
		return host.Start(ctx, plugin.RuntimeStartContext{})
	}
	if err := start(); err != nil {
		return err
	}
	appendEvent := func(id string) error {
		_, err := db.Update(ctx, func(tx *store.Tx) error {
			now := time.Now().UnixMilli()
			return tx.AppendEvent(store.Event{ID: id, CreatedAt: now, Type: "execution.completed", Subject: store.Subject{Kind: "thread", TypeID: "agent", ID: "source"}, Scope: "inbox", Source: "application", Data: raw(model.PublicExecution{ExecutionID: id, Status: "completed", StartedAt: now, FinishedAt: &now})})
		})
		return err
	}
	if err := appendEvent("source-first"); err != nil {
		return err
	}
	time.Sleep(beforeRestart)
	synctest.Wait()
	const consumer = "report.agent.inbox.events"
	work, ok, err := db.Snapshot().Work(consumer)
	if err != nil || !ok || len(peer.sends) != 1 || !slices.Equal(work.EventIDs, []string{"source-first"}) || work.ExecutionID == "" {
		return fmt.Errorf("first admission: sends=%d, work=%+v, err=%v", len(peer.sends), work, err)
	}
	if err = stop(); err != nil {
		return err
	}
	if peer.crashPhase != "scheduled" {
		path = peer.dbPath + ".checkpoint"
	}
	if err = start(); err != nil {
		return err
	}
	saved, revision, err := runtime.Settings()
	if err != nil {
		return err
	}
	profile := raw(map[string]string{"model": "replacement"})
	saved.Moku.ExecutionHarnesses["fixture"] = profile
	update, err := runtime.UpdateSettings(ctx, revision, saved)
	if err != nil || update.Status != "saved" || string(update.Settings.Moku.ExecutionHarnesses["fixture"]) != string(profile) {
		return fmt.Errorf("change settings during retry: %s, profile=%s, %v", update.Status, update.Settings.Moku.ExecutionHarnesses["fixture"], err)
	}
	if err = appendEvent("source-next"); err != nil {
		return err
	}
	if crashPhase != "transient" {
		time.Sleep(time.Until(peer.retryAt) - time.Millisecond)
		synctest.Wait()
		if peer.crashPhase == "running" && !peer.reconciled {
			return fmt.Errorf("reopened peer did not reconcile running execution")
		}
		restored, ok, err := db.Snapshot().Work(consumer)
		if err != nil || !ok || len(peer.sends) != 1 || restored.ID != work.ID || restored.Attempts != 0 || restored.ExecutionID != work.ExecutionID || !slices.Equal(restored.EventIDs, work.EventIDs) {
			return fmt.Errorf("sent before provider reset or lost batch after reopen: sends=%d, retained=%v, error=%v", len(peer.sends), ok, err)
		}
	}
	time.Sleep(15 * time.Second)
	synctest.Wait()
	if len(peer.sends) != 3 || !strings.Contains(peer.sends[0], "source-first") || !strings.Contains(peer.sends[1], "source-first") || !strings.Contains(peer.sends[2], "source-next") {
		return fmt.Errorf("expected first batch, its retry and next batch; got %d sends", len(peer.sends))
	}
	if peer.profiles[0] != peer.profiles[1] || peer.executions[0] == peer.executions[1] {
		return fmt.Errorf("retry did not start a fresh execution with its pinned profile: %v, %v", peer.profiles, peer.executions)
	}
	if peer.executions[2] == peer.executions[1] && peer.profiles[2] != peer.profiles[1] {
		return fmt.Errorf("steering changed the active profile: %v", peer.profiles)
	}
	for _, id := range []string{"source-first", "source-next"} {
		var outcome store.Outcome
		ok, err = db.Snapshot().Get("lifecycle-outcome:"+consumer+":"+id, &outcome)
		if err != nil || !ok || outcome != store.Processed {
			return fmt.Errorf("%s outcome=%q: %v", id, outcome, err)
		}
	}
	// Queued events can steer an already running retry. Admit another source
	// after both receipts settle to exercise a genuinely new batch.
	if err := appendEvent("source-fresh"); err != nil {
		return err
	}
	time.Sleep(time.Second)
	synctest.Wait()
	if len(peer.sends) != 4 || !strings.Contains(peer.sends[3], "source-fresh") || peer.executions[2] == peer.executions[3] || !strings.Contains(peer.profiles[3], "replacement") {
		return fmt.Errorf("fresh batch failed to adopt updated settings: %d sends, profiles=%v, executions=%v, saved=%s", len(peer.sends), peer.profiles, peer.executions, update.Settings.Moku.ExecutionHarnesses["fixture"])
	}
	return stop()
}
