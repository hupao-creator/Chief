package runtime_test

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/hosts/applicationhost"
	"github.com/hupao-creator/Chief/internal/plugins/applications/report"
	"github.com/hupao-creator/Chief/internal/plugins/applications/tag"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-SCOPED-HARNESS-HANDOFF. Each scope has a real consumer, private slot,
// batch, tag pool and report collection. A title, a completion event and its
// underlying execution have separate identities. The peer knows none of them.
func TestScopedHarnessHandoffProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		suffix := rapid.StringMatching("[a-z]{3,9}").Draw(t, "summary-marker")
		restart := rapid.SampledFrom([]int{2, 4}).Draw(t, "restart-at-switch")
		order := rapid.Permutation([]int{0, 1, 2}).Draw(t, "scope-order")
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
			scopes := []string{"/left/shared", "/right/shared", "inbox"}
			source := func(j int) string { return fmt.Sprintf("source-%d-%s", j, suffix) }
			fact := func(j, n int) (event, execution, summary string) {
				return fmt.Sprintf("event-%d-%d", j, n), fmt.Sprintf("run-%d-%d", j, n), fmt.Sprintf("Summary-%d-%d-%s", j, n, suffix)
			}
			title := func(j, n int) string { return fmt.Sprintf("Title-%d-%d-%s", j, n, suffix) }
			var db *store.Store
			var runtime *core.Runtime
			var host *applicationhost.Host
			open := func() {
				var err error
				db, err = store.Open(filepath.Join(root, "state.sqlite"))
				check(err)
				runtime, err = core.New(ctx, core.Config{Store: db, Harnesses: peers, DataDir: root, DefaultCwd: root})
				check(err)
			}
			start := func() {
				var err error
				host, err = applicationhost.New(ctx, applicationhost.Config{Store: db, Applications: []plugin.Application{tag.New(), report.New()}, BackgroundCapabilities: runtime.BackgroundCapabilities, SnapshotCapabilities: runtime.SnapshotCapabilities, DirectoryScopes: runtime.DirectoryScopes})
				check(err)
				check(runtime.SetApplications(ctx, host))
				check(host.Start(ctx, plugin.RuntimeStartContext{}))
			}
			stop := func() { check(runtime.Close(ctx)); check(db.Close()) }
			settle := func() { time.Sleep(300 * time.Millisecond); synctest.Wait() }
			open()
			defer stop()
			check(selectHandoffProfile(ctx, runtime, "peer-a", ""))
			_, err := db.Update(ctx, func(tx *store.Tx) error {
				var ids []string
				for j, scope := range scopes {
					cwd := scope
					if scope == "inbox" {
						cwd = ""
					}
					rec := model.ThreadRecord{SessionRecord: model.SessionRecord{ID: source(j), HarnessID: "peer-a", Cwd: cwd, Settings: raw(nil), SessionState: raw(nil)}, Title: title(j, -1)}
					if err := tx.Put("thread:"+rec.ID, rec); err != nil {
						return err
					}
					ids = append(ids, rec.ID)
					// Legacy processed outcomes predate target-delivery receipts. An event in SQLite
					// and its title inventory supply no native delivery witness.
					now := time.Now().UnixMilli()
					summary := "Legacy-undelivered-" + suffix
					if err := tx.AppendEvent(store.Event{ID: "legacy-" + rec.ID, Type: "execution.completed", CreatedAt: now, Scope: scope, Source: "application", Subject: store.Subject{Kind: "thread", TypeID: "agent", ID: rec.ID}, Data: raw(model.PublicExecution{ExecutionID: "undelivered", Status: "completed", Summary: &summary, StartedAt: now, FinishedAt: &now})}); err != nil {
						return err
					}
					suffix := "inbox"
					if scope != "inbox" {
						h := sha256.Sum256([]byte(scope))
						suffix = fmt.Sprintf("%x", h[:8])
					}
					consumer := "report.agent." + suffix + ".events"
					work := store.Work{ID: "legacy-batch", EventIDs: []string{"legacy-" + rec.ID}, Receipts: map[string]json.RawMessage{}}
					if err := tx.SetWork(consumer, "", work); err != nil {
						return err
					}
					if err := tx.SettleWork(consumer, work.ID, store.Processed); err != nil {
						return err
					}
				}
				return tx.SetOrder("threads", ids)
			})
			check(err)
			start()
			type slot struct {
				owner, exec string
				native      *handoffHandle
			}
			slots := map[string]slot{}
			reports := map[int]report.Summary{}
			for n, target := range []string{"peer-a", "peer-a", "peer-b", "peer-b", "peer-a", "peer-a"} {
				if n == 5 {
					bus.switchAccount()
				}
				before := len(bus.snapshot())
				switch n {
				case 1: // Settings change while both roles have a running batch.
					check(selectHandoffProfile(ctx, runtime, "peer-c", ""))
					check(selectHandoffProfile(ctx, runtime, "peer-b", ""))
				case 3:
					check(selectHandoffProfile(ctx, runtime, "peer-b", "model-only"))
				case 4:
					check(selectHandoffProfile(ctx, runtime, "peer-a", ""))
				}
				if n == restart {
					stop()
					open()
					start()
				}
				synctest.Wait()
				if len(bus.snapshot()) != before {
					t.Fatal("saving or reopening repeated a background send")
				}
				_, err := db.Update(ctx, func(tx *store.Tx) error {
					for _, j := range order {
						id, exec, summary := fact(j, n)
						var rec model.ThreadRecord
						if _, err := tx.Get("thread:"+source(j), &rec); err != nil {
							return err
						}
						now := time.Now().UnixMilli()
						execution := model.PublicExecution{ExecutionID: exec, Status: "completed", Summary: &summary, StartedAt: now, FinishedAt: &now}
						rec.Observation.LatestExecution = &execution
						rec.SessionState = raw(state{Observation: rec.Observation})
						rec.Title = title(j, n)
						rec.Revision++
						if err := tx.Put("thread:"+source(j), rec); err != nil {
							return err
						}
						ev := store.Event{CreatedAt: now, Scope: scopes[j], Source: "application", Subject: store.Subject{Kind: "thread", TypeID: "agent", ID: source(j)}}
						ev.ID, ev.Type, ev.Data = id, "execution.completed", raw(execution)
						if err := tx.AppendEvent(ev); err != nil {
							return err
						}
						ev.ID, ev.Type, ev.Data = "rename-"+id, "thread.title-changed", raw(map[string]string{"body": "private-title-event-payload"})
						if err := tx.AppendEvent(ev); err != nil {
							return err
						}
					}
					return nil
				})
				check(err)
				settle()
				round := bus.snapshot()[before:]
				if len(round) != 2*len(scopes) {
					t.Fatalf("work %d sent %d inputs for six consumers", n, len(round))
				}
				seen := map[string]bool{}
				for _, send := range round {
					current := send.input.Parts[0].Text
					j := -1
					for k := range scopes {
						if strings.Contains(current, source(k)) {
							j = k
							break
						}
					}
					if j < 0 {
						t.Fatalf("missing scoped source in %s", current)
					}
					role := filepath.Base(filepath.Dir(send.cwd))
					key := fmt.Sprintf("%s/%d", role, j)
					if seen[key] || send.peer != target {
						t.Fatalf("duplicate scope or stale target: %s at %s", key, send.peer)
					}
					seen[key] = true
					names := []string{}
					for _, binding := range send.native.open.Injection.Tools.Bindings {
						names = append(names, binding.Name)
					}
					slices.Sort(names)
					history := send.history.Text()
					if strings.Contains(current+history, "Legacy-undelivered") || strings.Contains(current+history, "private-title-event-payload") {
						t.Fatal("replayed an unproven legacy event or Tag event body")
					}
					for k := range scopes {
						if k != j && (strings.Contains(current+history, source(k)) || strings.Contains(current+history, fmt.Sprintf("Summary-%d-", k))) {
							t.Fatal("crossed directory or Inbox scope")
						}
					}
					if ((role == "tag" || n <= 2) && !strings.Contains(current, title(j, n))) || (n > 0 && strings.Contains(current, title(j, n-1))) {
						t.Fatal("scope inventory used stale titles")
					}
					switch role {
					case "tag":
						if !slices.Equal(names, []string{"assign_threads", "create_tag", "delete_tag", "read_statusbar", "update_tag"}) || history != "" || strings.Contains(current, "Summary-") {
							t.Fatalf("Tag leaked evidence or changed tools: %s", names)
						}
						_, status, ok := strings.Cut(current, "\nStatusbar: ")
						if !ok {
							t.Fatal("missing statusbar")
						}
						var s plugin.TagStatusbar
						check(json.Unmarshal([]byte(status), &s))
						if s.Pool != scopes[j] || s.Revision == "" || len(s.Threads) != 1 || s.Threads[0].ID != source(j) {
							t.Fatalf("wrong Tag snapshot: %+v", s)
						}
					case "report":
						if !slices.Equal(names, []string{"create_report", "list_reports", "read_report", "update_report"}) {
							t.Fatalf("wrong Report tools: %s", names)
						}
						eventID, exec, summary := fact(j, n)
						if !strings.Contains(current, eventID) || !strings.Contains(current, exec) || !strings.Contains(current, summary) {
							t.Fatal("current batch lost exact completion")
						}
						if n == 2 || n >= 4 {
							if send.history == nil {
								t.Fatalf("missing Report history on switch (round %d)", n)
							}
							for prior := 0; prior < n; prior++ {
								event, exec, summary := fact(j, prior)
								found := 0
								for _, item := range send.history.Items {
									if item.ID == event && item.ThreadID == source(j) && item.ExecutionID == exec && item.Text == summary {
										found++
									}
								}
								if found != 1 || strings.Contains(current, summary) {
									t.Fatalf("old completion lost, duplicated or in current work: %s, history=%s", event, history)
								}
							}
							if n >= 4 {
								doc := reports[j]
								_, bound, _ := fact(j, 2)
								found := false
								for _, item := range send.history.Items {
									if item.Kind == "report" && item.ID == doc.ID {
										found = true
										if item.Revision == nil || *item.Revision != doc.Revision || item.ThreadID != source(j) || item.ExecutionID != bound {
											t.Fatalf("report reference changed its source or revision: %+v", item)
										}
									}
								}
								if found != (j != order[0]) {
									t.Fatalf("report reference does not match its witnessed execution: %+v in %s", doc, history)
								}
							}
							if strings.Contains(history, summary) {
								t.Fatal("current evidence recurred as history")
							}
						} else if history != "" {
							t.Fatal("same binding received another handoff")
						}
						if n == 2 { // Phase zero and its steer wrote no report.
							var writer plugin.ToolBinding
							for _, b := range send.native.open.Injection.Tools.Bindings {
								if b.Name == "create_report" {
									writer = b
								}
							}
							bound := exec
							if j == order[0] {
								// This report links to the same source Thread but a completed
								// execution that predates native delivery tracking.
								bound = "undelivered"
								_, err := db.Update(ctx, func(tx *store.Tx) error {
									var rec model.ThreadRecord
									if _, err := tx.Get("thread:"+source(j), &rec); err != nil {
										return err
									}
									rec.Observation.LatestExecution.ExecutionID = bound
									rec.SessionState = raw(state{Observation: rec.Observation})
									rec.Revision++
									return tx.Put("thread:"+source(j), rec)
								})
								check(err)
							}
							call := plugin.ToolCall{CallID: "save-once", Arguments: raw(map[string]any{"title": "Source " + source(j), "emoji": "📌", "shortDescription": "Saved after switching", "html": "<p>Evidence</p>", "coverHTML": "<div>Evidence</div>", "relatedExecutions": []map[string]string{{"threadId": source(j), "executionId": bound}}})}
							first, err := writer.Execute(ctx, call)
							check(err)
							var document report.Summary
							check(json.Unmarshal(first, &document))
							if document.ID == "" {
								t.Fatal("missing saved report ID")
							}
							reports[j] = document
							repeat, err := writer.Execute(ctx, call)
							check(err)
							if string(first) != string(repeat) {
								t.Fatal("duplicate report write changed receipt")
							}
						}
					default:
						t.Fatalf("unknown role: %s", role)
					}
					old := slots[key]
					if n > 0 && old.owner != send.owner {
						t.Fatal("replaced the stable private slot")
					}
					if n == 1 && old.exec != send.exec {
						t.Fatal("steering escaped its admitted batch")
					}
					if (n == 0 || n == 2 || n >= 4) != model.IsNull(send.prior) {
						t.Fatalf("round %d: native state did not match compatible binding", n)
					}
					slots[key] = slot{send.owner, send.exec, send.native}
				}
				if n != 0 {
					for _, s := range slots {
						check(s.native.finish(ctx))
					}
					settle()
				}
				docs, err := host.Catalog(ctx)
				check(err)
				want := 0
				if n >= 2 {
					want = len(scopes)
				}
				if len(docs) != want {
					t.Fatalf("round %d: got %d reports, want %d", n, len(docs), want)
				}
			}
			check(runtime.ClearHistory(ctx))
			settle()
			before := len(bus.snapshot())
			_, err = db.Update(ctx, func(tx *store.Tx) error {
				now := time.Now().UnixMilli()
				return tx.AppendEvent(store.Event{ID: "new-epoch-event", Type: "execution.completed", CreatedAt: now, Scope: "inbox", Source: "application", Subject: store.Subject{Kind: "thread", TypeID: "agent", ID: "new-source"}, Data: raw(model.PublicExecution{ExecutionID: "new-exec", Status: "completed", StartedAt: now, FinishedAt: &now})})
			})
			check(err)
			settle()
			fresh := bus.snapshot()[before:]
			if len(fresh) != 1 || fresh[0].history != nil || strings.Contains(string(raw(fresh[0].input)), suffix) {
				t.Fatal("clear resurrected background evidence")
			}
			check(fresh[0].native.finish(ctx))
		})
	})
}
