package runtime_test

import (
	"context"
	"encoding/json"
	"path/filepath"
	"strings"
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
	"github.com/hupao-creator/Chief/internal/plugins/applications/tag"
	"github.com/hupao-creator/Chief/internal/services/attachments"
	"github.com/hupao-creator/Chief/internal/services/moku"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-ROLE-HANDOFF-DELIVERY puts faults on either side of the native write.
// In both cases the same Runtime and SQLite have already admitted the input.
func TestRoleHandoffDeliveryProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		reopen := rapid.Bool().Draw(t, "restart-before-retry")
		delay := time.Duration(rapid.IntRange(1, 5).Draw(t, "seconds-before-restart")) * time.Second
		marker := rapid.StringMatching("[a-z]{4,12}").Draw(t, "event-suffix")
		for _, fault := range []string{"before-write", "lost-ack"} {
			root := test.TempDir()
			rapid.SyncTest(t, func(t *rapid.T) {
				ctx := context.Background()
				check := func(err error) {
					t.Helper()
					if err != nil {
						t.Fatal(err)
					}
				}
				seed, subject, next := "seed-"+marker, "handoff-"+marker, "next-"+marker
				bus := &handoffBus{faultMarker: subject, faultAt: fault}
				peers := handoffPeers(bus)
				var db *store.Store
				var runtime *core.Runtime
				start := func() {
					var err error
					db, err = store.Open(filepath.Join(root, "state.sqlite"))
					check(err)
					runtime, err = core.New(ctx, core.Config{Store: db, Harnesses: peers, DefaultCwd: root, DataDir: root})
					check(err)
					host, err := applicationhost.New(ctx, applicationhost.Config{Store: db, Applications: []plugin.Application{report.New()},
						BackgroundCapabilities: runtime.BackgroundCapabilities, SnapshotCapabilities: runtime.SnapshotCapabilities, DirectoryScopes: runtime.DirectoryScopes})
					check(err)
					check(runtime.SetApplications(ctx, host))
					check(host.Start(ctx, plugin.RuntimeStartContext{}))
				}
				stop := func() { check(runtime.Close(ctx)); check(db.Close()) }
				settle := func(d time.Duration) { time.Sleep(d); synctest.Wait() }
				appendEvent := func(id string) {
					_, err := db.Update(ctx, func(tx *store.Tx) error {
						now := time.Now().UnixMilli()
						return tx.AppendEvent(store.Event{ID: id, Type: "execution.completed", Source: "application", Scope: "inbox", CreatedAt: now,
							Subject: store.Subject{Kind: "thread", TypeID: "agent", ID: "task"},
							Data:    raw(model.PublicExecution{ExecutionID: "exec-" + id, Summary: new("summary-" + id), Status: "completed", StartedAt: now, FinishedAt: &now})})
					})
					check(err)
				}
				start()
				defer stop()
				check(selectHandoffProfile(ctx, runtime, "peer-a", ""))
				appendEvent(seed)
				settle(time.Second)
				check(selectHandoffProfile(ctx, runtime, "peer-b", ""))
				appendEvent(subject)
				settle(delay)
				first := bus.snapshot()
				wantBeforeRetry := 1
				if fault == "lost-ack" {
					wantBeforeRetry++
				}
				if len(first) != wantBeforeRetry || first[0].peer != "peer-a" {
					t.Fatalf("%s before retry: %d native inputs, want %d", fault, len(first), wantBeforeRetry)
				}
				if reopen {
					stop()
					start()
				}
				settle(2 * time.Minute)
				sends := bus.snapshot()
				if len(sends) != 2 || sends[1].peer != "peer-b" || !strings.Contains(sends[1].history.Text(), seed) {
					t.Fatalf("%s must cause exactly one B write with A history, observed %d writes", fault, len(sends)-1)
				}
				const consumer = "report.agent.inbox.events"
				want := store.Processed
				if fault == "lost-ack" {
					want = store.Failed
				}
				var outcome store.Outcome
				ok, err := db.Snapshot().Get("lifecycle-outcome:"+consumer+":"+subject, &outcome)
				check(err)
				if !ok || outcome != want {
					t.Fatalf("%s outcome %q, want %q", fault, outcome, want)
				}
				check(selectHandoffProfile(ctx, runtime, "peer-c", ""))
				appendEvent(next)
				settle(time.Second)
				sends = bus.snapshot()
				if len(sends) != 3 || sends[2].peer != "peer-c" {
					t.Fatalf("%s blocked subsequent batch or triggered extra work", fault)
				}
				history := sends[2].history.Text()
				if !strings.Contains(history, seed) || strings.Contains(history, subject) != (fault == "before-write") || strings.Contains(history, next) {
					t.Fatalf("%s forwarded unconfirmed evidence or lost confirmed history: %s", fault, history)
				}
				if !reopen && sends[1].delivery.Accepted() == nil {
					t.Fatal("late acknowledgement modified a replacement generation")
				}
			})
		}
	})
}

// PBT-ROLE-OWNER-RECOVERY starts from a database image containing three live
// roles. Clean shutdown of the originating process cannot alter the image.
func TestRoleOwnerRecoveryProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		legacy := rapid.Bool().Draw(t, "alpha-without-binding")
		marker := "pre-crash-" + rapid.StringMatching("[a-z]{5,12}").Draw(t, "private-state-marker")
		root := test.TempDir()
		rapid.SyncTest(t, func(t *rapid.T) {
			ctx := context.Background()
			check := func(err error) {
				t.Helper()
				if err != nil {
					t.Fatal(err)
				}
			}
			bus := &handoffBus{holdBackground: true}
			peers := handoffPeers(bus)
			files := attachments.NewWithClientStorage(filepath.Join(root, "attachments"), root)
			path := filepath.Join(root, "state.sqlite")
			restore := path + ".checkpoint"
			var db *store.Store
			var runtime *core.Runtime
			var co *moku.Coordinator
			start := func(path string, alpha bool) {
				var err error
				db, err = store.Open(path)
				check(err)
				if alpha {
					_, err = db.Update(ctx, func(tx *store.Tx) error {
						for _, key := range append(tx.Snapshot().Keys("private-session:"), "moku-applied-settings") {
							var row map[string]json.RawMessage
							if _, err := tx.Get(key, &row); err != nil {
								return err
							}
							delete(row, "nativeIdentity")
							if err := tx.Put(key, row); err != nil {
								return err
							}
						}
						for _, key := range tx.Snapshot().Keys("role-continuity:") {
							if err := tx.Delete(key); err != nil {
								return err
							}
						}
						return nil
					})
					check(err)
				}
				runtime, err = core.New(ctx, core.Config{Store: db, Harnesses: peers, DataDir: root, DefaultCwd: root, Attachments: files})
				check(err)
				co, err = moku.New(chiefHandoffConfiguration(runtime, root, peers, files))
				check(err)
				runtime.SetMoku(co)
				check(co.Start(ctx, plugin.RuntimeStartContext{Reason: "startup"}))
				host, err := applicationhost.New(ctx, applicationhost.Config{Store: db, Applications: []plugin.Application{report.New(), tag.New()},
					BackgroundCapabilities: runtime.BackgroundCapabilities, SnapshotCapabilities: runtime.SnapshotCapabilities, DirectoryScopes: runtime.DirectoryScopes})
				check(err)
				check(runtime.SetApplications(ctx, host))
				check(host.Start(ctx, plugin.RuntimeStartContext{}))
			}
			stop := func() { check(runtime.Close(ctx)); check(db.Close()) }
			settle := func(d time.Duration) { time.Sleep(d); synctest.Wait() }
			work := func(id string) {
				check(co.Submit(ctx, moku.SubmitRequest{Input: model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: id}}}}))
				_, err := db.Update(ctx, func(tx *store.Tx) error {
					now := time.Now().UnixMilli()
					record := model.ThreadRecord{SessionRecord: model.SessionRecord{ID: id, HarnessID: "peer-a", Settings: raw(nil), SessionState: raw(nil)}, Title: id}
					if err := tx.Put("thread:"+id, record); err != nil {
						return err
					}
					ev := store.Event{ID: id, Type: "execution.completed", CreatedAt: now, Scope: "inbox", Source: "application", Subject: store.Subject{Kind: "thread", TypeID: "agent", ID: id},
						Data: raw(model.PublicExecution{ExecutionID: "exec-" + id, Status: "completed", Summary: &id, StartedAt: now, FinishedAt: &now})}
					if err := tx.AppendEvent(ev); err != nil {
						return err
					}
					ev.ID, ev.Type, ev.Data = "rename-"+id, "thread.title-changed", raw(map[string]string{"title": id})
					return tx.AppendEvent(ev)
				})
				check(err)
				settle(time.Second)
			}
			start(path, false)
			check(selectHandoffProfile(ctx, runtime, "peer-a", ""))
			work(marker)
			if got := len(bus.snapshot()); got != 3 {
				t.Fatalf("initial live role inputs: %d", got)
			}
			image, err := sqlite.Open(path, true)
			check(err)
			check(image.Exec("VACUUM INTO ?", restore))
			check(image.Close())
			stop()

			bus.switchAccount()
			bus.mu.Lock()
			bus.holdBackground = false
			var foreignOpen bool
			bus.observeOpen = func(prior json.RawMessage) {
				foreignOpen = foreignOpen || strings.Contains(string(prior), marker)
			}
			bus.mu.Unlock()
			start(restore, legacy)
			defer stop()
			settle(2 * time.Minute)
			if got := len(bus.snapshot()); got != 3 {
				t.Fatalf("cold recovery resubmitted %d old inputs", got-3)
			}
			const current = "work-in-new-account"
			work(current)
			sends := bus.snapshot()[3:]
			if len(sends) != 3 {
				t.Fatalf("expected three fresh roles, got %d", len(sends))
			}
			for _, send := range sends {
				role := filepath.Base(filepath.Dir(send.cwd))
				if !model.IsNull(send.prior) || !strings.Contains(send.input.Parts[0].Text, current) {
					t.Fatalf("%s new account input or native state was stale: input=%s, prior=%s", role, send.input.Parts[0].Text, send.prior)
				}
				wantHistory := role != "tag" && (role != "report" || !legacy)
				if strings.Contains(send.history.Text(), marker) != wantHistory {
					t.Fatalf("%s recovery got unexpected evidence: %s", role, send.history.Text())
				}
				check(send.native.finish(ctx))
			}
			bus.mu.Lock()
			opened := foreignOpen
			bus.mu.Unlock()
			if opened {
				t.Fatal("adapter Open received another account's private state")
			}
		})
	})
}
