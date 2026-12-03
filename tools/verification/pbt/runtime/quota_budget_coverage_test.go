package runtime_test

import (
	"context"
	"encoding/json"
	"fmt"
	"path/filepath"
	"slices"
	"sync"
	"testing/synctest"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/hosts/applicationhost"
	"github.com/hupao-creator/Chief/internal/plugins/applications/report"
	"github.com/hupao-creator/Chief/internal/plugins/applications/tag"
)

// Hold the private terminal read while the user saves the disabled setting.
// The runner sees both a real failed execution and a cancelled attempt.
type budgetQuotaPeer struct {
	reportQuotaPeer
	readOnce                sync.Once
	reading, release        chan struct{}
	ordinary, reports, tags int
}

type budgetQuotaState struct {
	reportQuotaState
	peer *budgetQuotaPeer
}

func (s budgetQuotaState) BackgroundRetryAt(data json.RawMessage) (int64, error) {
	at, err := s.reportQuotaState.BackgroundRetryAt(data)
	if at != 0 && err == nil {
		s.peer.readOnce.Do(func() {
			close(s.peer.reading)
			<-s.peer.release
		})
	}
	return at, err
}

func (p *budgetQuotaPeer) SessionState() plugin.SessionStateAdapter { return budgetQuotaState{peer: p} }

func (p *budgetQuotaPeer) Open(ctx context.Context, q plugin.OpenContext) (plugin.Handle, error) {
	isReport := slices.ContainsFunc(q.Injection.Tools.Bindings, func(tool plugin.ToolBinding) bool { return tool.Name == "create_report" })
	return &budgetQuotaHandle{handle: handle{ctx: ctx, open: q}, peer: p, report: isReport}, nil
}

type budgetQuotaHandle struct {
	handle
	peer   *budgetQuotaPeer
	report bool
}

func (h *budgetQuotaHandle) Send(ctx context.Context, q plugin.SendRequest) error {
	if err := h.handle.Send(ctx, q); err != nil {
		return err
	}
	var current quotaObservation
	if err := json.Unmarshal(h.open.SessionState.Read(), &current); err != nil {
		return err
	}
	now := time.Now()
	ex := current.Observation.LatestExecution
	ex.Status, ex.FinishedAt = "completed", new(now.UnixMilli())
	if h.report {
		h.peer.reports++
		if h.peer.reports <= h.peer.ordinary+1 {
			ex.Status, ex.Error = "failed", new("Provider request failed")
		}
		if h.peer.reports == h.peer.ordinary+1 {
			h.peer.retryAt = now.Add(h.peer.delay)
			current.QuotaRetryAt = h.peer.retryAt.UnixMilli()
		}
	} else {
		h.peer.tags++
		if h.peer.tags == 1 {
			ex.Status, ex.Error = "failed", new("Provider request failed")
		}
	}
	return h.open.SessionState.Commit(ctx, raw(current))
}

func reportQuotaDisableRecovery(root string, cooldown time.Duration, ordinary int) error {
	ctx := context.Background()
	db, err := store.Open(filepath.Join(root, "state.sqlite"))
	if err != nil {
		return err
	}
	defer db.Close()
	peer := &budgetQuotaPeer{reading: make(chan struct{}), release: make(chan struct{}), ordinary: ordinary}
	peer.delay = cooldown
	r, err := core.New(ctx, core.Config{Store: db, Harnesses: map[string]plugin.Harness{"fixture": peer}, DataDir: root, DefaultCwd: root})
	if err != nil {
		return err
	}
	defer r.Close(ctx)
	release := sync.OnceFunc(func() { close(peer.release) })
	defer release()
	host, err := applicationhost.New(ctx, applicationhost.Config{Store: db, Applications: []plugin.Application{report.New(), tag.New()}, BackgroundCapabilities: r.BackgroundCapabilities, SnapshotCapabilities: r.SnapshotCapabilities, DirectoryScopes: r.DirectoryScopes})
	if err != nil {
		return err
	}
	if err = r.SetApplications(ctx, host); err != nil {
		return err
	}
	if err = host.Start(ctx, plugin.RuntimeStartContext{}); err != nil {
		return err
	}
	appendEvent := func(id, eventType string, data any) error {
		_, err := db.Update(ctx, func(tx *store.Tx) error {
			return tx.AppendEvent(store.Event{ID: id, CreatedAt: time.Now().UnixMilli(), Type: eventType, Subject: store.Subject{Kind: "thread", TypeID: "agent", ID: "source"}, Scope: "inbox", Source: "application", Data: raw(data)})
		})
		return err
	}
	setEnabled := func(enabled bool) error {
		settings, rev, err := r.Settings()
		if err != nil {
			return err
		}
		for i := range settings.PluginSettings {
			if settings.PluginSettings[i].ID == report.SettingsID {
				settings.PluginSettings[i].Value = raw(map[string]any{"mode": "inherit", "enabled": enabled})
			}
		}
		result, err := r.UpdateSettings(ctx, rev, settings)
		if err != nil || result.Status != "saved" {
			return fmt.Errorf("set report enabled=%t: %s, %v", enabled, result.Status, err)
		}
		return nil
	}
	now := time.Now().UnixMilli()
	if err = appendEvent("report-source", "execution.completed", model.PublicExecution{ExecutionID: "report-source", Status: "completed", StartedAt: now - 1, FinishedAt: &now}); err != nil {
		return err
	}
	select {
	case <-peer.reading:
	case <-time.After(time.Minute):
		return fmt.Errorf("report did not reach its quota failure after %d ordinary failures (%d sends)", ordinary, peer.reports)
	}
	if err = setEnabled(false); err != nil {
		return err
	}
	release()
	synctest.Wait()
	if err = setEnabled(true); err != nil {
		return err
	}
	if err = appendEvent("tag-source", "thread.title-changed", map[string]string{"title": "Fixture task"}); err != nil {
		return err
	}
	time.Sleep(time.Until(peer.retryAt) - time.Millisecond)
	synctest.Wait()
	const reportConsumer = "report.agent.inbox.events"
	work, ok, err := db.Snapshot().Work(reportConsumer)
	if err != nil || !ok || work.Attempts != int64(ordinary) || work.NextAttemptAt != peer.retryAt.UnixMilli() || peer.reports != ordinary+1 {
		return fmt.Errorf("quota recovery after disable: %d sends, attempts=%d (want %d), deadline=%d (want %d), retained=%t, err=%v", peer.reports, work.Attempts, ordinary, work.NextAttemptAt, peer.retryAt.UnixMilli(), ok, err)
	}
	var outcome store.Outcome
	if ok, err := db.Snapshot().Get("lifecycle-outcome:tag.agent.inbox.events:tag-source", &outcome); err != nil || !ok || outcome != store.Processed || peer.tags != 2 {
		return fmt.Errorf("tag retry during report cooldown: %d sends, outcome=%q, err=%v", peer.tags, outcome, err)
	}
	time.Sleep(time.Second)
	synctest.Wait()
	if ok, err := db.Snapshot().Get("lifecycle-outcome:"+reportConsumer+":report-source", &outcome); err != nil || !ok || outcome != store.Processed || peer.reports != ordinary+2 {
		return fmt.Errorf("report settlement after reset: %d sends, outcome=%q, err=%v", peer.reports, outcome, err)
	}
	return nil
}
