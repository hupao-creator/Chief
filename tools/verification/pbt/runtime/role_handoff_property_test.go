package runtime_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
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
	"github.com/hupao-creator/Chief/internal/platform/transport"
	"github.com/hupao-creator/Chief/internal/services/attachments"
	"github.com/hupao-creator/Chief/internal/services/moku"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// Observe the two sides of the transport independently. Local admission can be
// durable before a native write. An echo, when enabled, belongs to that input.
type handoffPeer struct {
	harness
	id  string
	bus *handoffBus
}
type handoffBus struct {
	mu             sync.Mutex
	sends          []handoffSend
	holdBackground bool
	namespace      string
	faultAt        string
	faultMarker    string
	observeOpen    func(json.RawMessage)
	failOpen       bool
}
type handoffSend struct {
	peer, owner, cwd, exec string
	prior, profile         json.RawMessage
	input                  model.AgentInput
	history                *plugin.RoleHandoff
	context                []plugin.ContextEntry
	native                 *handoffHandle
	delivery               *plugin.InputDelivery
}
type handoffHandle struct {
	handle
	peer *handoffPeer
}

func (p *handoffPeer) Descriptor() plugin.HarnessDescriptor {
	return roleSettingsHarness{id: p.id}.Descriptor()
}
func (p *handoffPeer) RoleSessionIdentity(context.Context, string, json.RawMessage) (string, error) {
	p.bus.mu.Lock()
	defer p.bus.mu.Unlock()
	return p.id + "/account/" + p.bus.namespace, nil
}
func (b *handoffBus) switchAccount() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.namespace = "different-account"
}
func (*handoffPeer) Settings() plugin.HarnessSettings { return reportQuotaSettings{} }
func (p *handoffPeer) Open(ctx context.Context, o plugin.OpenContext) (plugin.Handle, error) {
	p.bus.mu.Lock()
	if p.bus.observeOpen != nil {
		p.bus.observeOpen(o.SessionState.Read())
	}
	fail := p.bus.failOpen
	p.bus.mu.Unlock()
	if fail {
		return nil, errors.New("fixture native startup failed")
	}
	return &handoffHandle{handle: handle{ctx: ctx, open: o}, peer: p}, nil
}
func (h *handoffHandle) Send(ctx context.Context, q plugin.SendRequest) error {
	record := h.open.ReadThread()
	prior := h.open.SessionState.Read()
	if err := h.handle.Send(ctx, q); err != nil {
		return err
	}
	bus := h.peer.bus
	bus.mu.Lock()
	fault := ""
	if bus.faultAt != "" && strings.Contains(q.Input.Parts[0].Text, bus.faultMarker) {
		fault, bus.faultAt = bus.faultAt, ""
	}
	bus.mu.Unlock()
	if fault == "before-write" {
		return errors.New("fixture stopped after local admission, before writing to target")
	}
	if err := q.Delivery.BeforeWrite(); err != nil {
		return err
	}
	bus.mu.Lock()
	bus.sends = append(bus.sends, handoffSend{peer: h.peer.id, owner: record.ID, cwd: record.Cwd, exec: q.ExecutionID,
		prior: prior, profile: record.Settings, input: q.Input, history: q.Handoff, context: q.ContextEntries, native: h, delivery: q.Delivery})
	hold := bus.holdBackground
	bus.mu.Unlock()
	if fault == "lost-ack" {
		return errors.New("fixture lost the response after receiving the input")
	}
	if err := q.Delivery.Accepted(); err != nil {
		return err
	}
	// Ordinary task and internal notifications finish without invoking any tools.
	if h.open.Injection == nil || (q.Input.Presentation == "internal" && !hold) {
		return h.finish(ctx)
	}
	return nil
}
func (h *handoffHandle) finish(ctx context.Context) error {
	var s state
	if err := json.Unmarshal(h.open.SessionState.Read(), &s); err != nil {
		return err
	}
	ex := s.Observation.LatestExecution
	if ex == nil || ex.Terminal() {
		return nil
	}
	ex.Status = "completed"
	ex.FinishedAt = new(time.Now().UnixMilli())
	return h.open.SessionState.Commit(ctx, raw(s))
}
func (b *handoffBus) snapshot() []handoffSend {
	b.mu.Lock()
	defer b.mu.Unlock()
	return slices.Clone(b.sends)
}
func handoffPeers(bus *handoffBus) map[string]plugin.Harness {
	result := map[string]plugin.Harness{}
	for _, id := range []string{"peer-a", "peer-b", "peer-c"} {
		result[id] = &handoffPeer{id: id, bus: bus}
	}
	return result
}
func selectHandoffProfile(ctx context.Context, r *core.Runtime, id, modelID string) error {
	s, rev, err := r.Settings()
	if err != nil {
		return err
	}
	s.Moku.HostHarnessPreference = id
	s.Moku.TargetHarnessIDs = []string{"peer-a"}
	if modelID != "" {
		if s.Moku.ExecutionHarnesses == nil {
			s.Moku.ExecutionHarnesses = map[string]json.RawMessage{}
		}
		s.Moku.ExecutionHarnesses[id] = raw(map[string]string{"model": modelID})
	}
	result, err := r.UpdateSettings(ctx, rev, s)
	if err == nil && result.Status != "saved" {
		return fmt.Errorf("settings save: %s", result.Status)
	}
	return err
}
func chiefHandoffConfiguration(r *core.Runtime, root string, peers map[string]plugin.Harness, files *attachments.Repository) moku.Configuration {
	cfg := chiefToolConfiguration(r, root, peers)
	cfg.CanonicalizeInput, cfg.RetainInput = files.CanonicalizeInput, files.RetainInput
	cfg.WithSettingsAdmission, cfg.PrepareSettings = r.WithConfigurationAdmission, r.PrepareSettings
	cfg.SuperThreadContext = func(_ context.Context, id string) (json.RawMessage, error) {
		return raw(map[string]string{"id": id, "summary": "current-source-" + id}), nil
	}
	cfg.ConfigureSession = func(ctx context.Context, id string, rev int64, c moku.SessionConfiguration) error {
		return r.ConfigureMokuThread(ctx, id, rev, c.HarnessID, c.Settings, c.AppliedSettings, c.SettingsRevision, c.Cwd, c.NativeIdentity)
	}
	cfg.ReadSessionConfiguration = func() (moku.SessionConfiguration, error) {
		c, err := r.ReadMokuConfiguration()
		return moku.SessionConfiguration{NativeIdentity: c.NativeIdentity, HarnessID: c.HarnessID, Cwd: c.Cwd, Settings: c.Settings, AppliedSettings: c.AppliedSettings, SettingsRevision: c.SettingsRevision, Unapplied: c.Unapplied}, err
	}
	toCore := func(c moku.SessionConfiguration) core.MokuConfiguration {
		return core.MokuConfiguration{NativeIdentity: c.NativeIdentity, HarnessID: c.HarnessID, Cwd: c.Cwd, Settings: c.Settings, AppliedSettings: c.AppliedSettings, SettingsRevision: c.SettingsRevision, Unapplied: c.Unapplied, PreserveHistory: c.PreserveHistory}
	}
	cfg.EnsureSession = func(ctx context.Context, c moku.SessionConfiguration) (model.ThreadRecord, error) {
		return r.EnsureConfiguredMokuThread(ctx, toCore(c))
	}
	cfg.ReplaceSession = func(ctx context.Context, id string, c moku.SessionConfiguration) (model.ThreadRecord, error) {
		return r.ReplaceConfiguredMokuThread(ctx, id, toCore(c))
	}
	return cfg
}

// PBT-CHIEF-HARNESS-HANDOFF exercises real settings, admission, tool receipts,
// owner replacement, native admission and SQLite reopen using the public inputs.
func TestChiefHarnessHandoffProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		root := test.TempDir()
		marker := rapid.StringMatching("[a-z]{4,16}").Draw(t, "user-marker")
		reopen := rapid.IntRange(1, 2).Draw(t, "reopen-before-segment")
		detour := rapid.Bool().Draw(t, "unused-intermediate-selection")
		clearChief := rapid.Bool().Draw(t, "clear-chief-only")
		rapid.SyncTest(t, func(t *rapid.T) {
			ctx := context.Background()
			check := func(err error) {
				t.Helper()
				if err != nil {
					t.Fatal(err)
				}
			}
			bus := &handoffBus{}
			peers := handoffPeers(bus)
			var db *store.Store
			var runtime *core.Runtime
			var co *moku.Coordinator
			files := attachments.NewWithClientStorage(filepath.Join(root, "attachments"), root)
			start := func() {
				var err error
				db, err = store.Open(filepath.Join(root, "state.sqlite"))
				check(err)
				runtime, err = core.New(ctx, core.Config{Store: db, Harnesses: peers, DataDir: root, DefaultCwd: root, Attachments: files})
				check(err)
				co, err = moku.New(chiefHandoffConfiguration(runtime, root, peers, files))
				check(err)
				runtime.SetMoku(co)
				check(co.Start(ctx, plugin.RuntimeStartContext{Reason: "startup"}))
				synctest.Wait()
			}
			stop := func() { check(runtime.Close(ctx)); check(db.Close()) }
			start()
			defer stop()
			const picture = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jylkAAAAASUVORK5CYII="
			image, err := base64.StdEncoding.DecodeString(picture)
			check(err)
			attachment, err := files.StageStream(ctx, "drawing.png", int64(len(image)), fmt.Sprintf("%x", sha256.Sum256(image)), bytes.NewReader(image))
			check(err)
			second, err := files.StageStream(ctx, "review.png", int64(len(image)), fmt.Sprintf("%x", sha256.Sum256(image)), bytes.NewReader(image))
			check(err)
			var ownerIDs, previous []string
			legacyInput := "Earlier-alpha-" + marker
			var childID, childExec string
			var oldTool plugin.ToolBinding
			var oldExec string
			for segment, id := range []string{"peer-a", "peer-b", "peer-a", "peer-a"} {
				if segment == 3 {
					bus.switchAccount()
				}
				if segment > 0 && segment < 3 && detour {
					check(selectHandoffProfile(ctx, runtime, "peer-c", ""))
				}
				before := len(bus.snapshot())
				check(selectHandoffProfile(ctx, runtime, id, ""))
				if segment == reopen {
					stop()
					start()
				}
				if len(bus.snapshot()) != before {
					t.Fatalf("saving or reopening sent a native input at segment %d: %+v", segment, bus.snapshot()[before:])
				}
				request := fmt.Sprintf("Turn-%d-%s", segment, marker)
				parts := []model.AgentInputPart{{Kind: "text", Text: request}}
				if segment <= 1 {
					file := []model.Attachment{attachment, second}[segment]
					parts = append(parts, model.AgentInputPart{Kind: "image", File: &model.InputFile{ID: file.ID}})
				}
				directory := filepath.Join(root, fmt.Sprintf("directory-%d", segment))
				parts = append(parts, model.AgentInputPart{Kind: "mention", PathType: "directory", Name: filepath.Base(directory), Path: directory})
				reportID := fmt.Sprintf("report-%d-%s", segment, marker)
				check(co.Submit(ctx, moku.SubmitRequest{Input: model.AgentInput{Parts: parts}, SuperThreadID: &reportID}))
				synctest.Wait()
				sends := bus.snapshot()
				if len(sends) != before+1 {
					t.Fatalf("one submission delivered %d native inputs", len(sends)-before)
				}
				first := sends[before]
				if first.peer != id || !model.IsNull(first.prior) || slices.Contains(ownerIDs, first.owner) {
					t.Fatal("switch reused native state, owner or intermediate selection")
				}
				ownerIDs = append(ownerIDs, first.owner)
				if first.input.Parts[0].Text != request || len(first.input.Parts) != len(parts) {
					t.Fatal("handoff changed current input")
				}
				if segment <= 1 && first.input.Parts[1].File.ID != parts[1].File.ID {
					t.Fatal("current attachment lost")
				}
				entries := string(raw(first.context))
				if !strings.Contains(entries, directory) || !strings.Contains(entries, "current-source-"+reportID) || (segment > 0 && strings.Contains(entries, fmt.Sprintf("directory-%d", segment-1))) {
					t.Fatal("current workspace or Super Thread source was stale")
				}
				tool := func(name string) plugin.ToolBinding {
					inj := first.native.open.Injection
					if inj == nil || inj.Tools.Mode != "exclusive" {
						t.Fatal("missing exclusive tool authority")
					}
					for _, b := range inj.Tools.Bindings {
						if b.Name == name {
							return b
						}
					}
					t.Fatalf("missing tool %s", name)
					return plugin.ToolBinding{}
				}
				history := ""
				if first.history != nil {
					history = first.history.Text()
				}
				if segment == 0 && history != "" {
					t.Fatal("first segment included foreign history")
				}
				var last int
				for _, word := range previous {
					pos := strings.Index(history, word)
					if pos < last || strings.Count(history, word) != 1 {
						t.Fatalf("expected once in chronological order: %s in %s", word, history)
					}
					last = pos
				}
				inj := first.native.open.Injection
				higher := string(raw([]any{inj.Seed, inj.Instructions, inj.ContextEntries, first.context}))
				for _, word := range previous {
					if strings.Contains(higher, word) {
						t.Fatal("history reached instructions or generic context")
					}
				}
				if segment > 0 {
					if strings.Contains(history, attachment.ID) || strings.Contains(history, attachment.Path) || strings.Contains(history, picture) || strings.Contains(history, "private-dispatch-arguments") || strings.Contains(history, "current-source-") || strings.Contains(history, "failed-talk-secret") {
						t.Fatal("handoff disclosed attachment authority or tool arguments")
					}
					if !strings.Contains(history, childID) || !strings.Contains(history, childExec) || !strings.Contains(history, "accepted") || !strings.Contains(history, "missing-target") || !strings.Contains(history, "rejected") {
						t.Fatalf("lost settled dispatch facts: %s", history)
					}
					unknown := slices.ContainsFunc(first.history.Items, func(item plugin.RoleHistoryItem) bool {
						return item.Kind == "create_thread" && (item.Status == "unknown" || item.Status == model.ToolUncertain)
					})
					failed := slices.ContainsFunc(first.history.Items, func(item plugin.RoleHistoryItem) bool {
						return item.Kind == "send_to_thread" && item.Status == "failed"
					})
					if !unknown || !failed {
						t.Fatalf("lost unknown or failed legacy dispatch: %s", history)
					}
					if !strings.Contains(history, "older-brief.pdf") || strings.Contains(history, "private-alpha-file") {
						t.Fatal("legacy attachment name or ownership changed")
					}
					if _, err := files.Preview(ctx, first.owner, attachment.ID); err == nil {
						t.Fatal("new owner gained access to an old attachment")
					}
					if _, err := oldTool.Execute(ctx, plugin.ToolCall{CallID: "late", ExecutionID: oldExec, Arguments: raw(map[string]string{"text": "late-owner-reply"})}); err == nil {
						t.Fatal("old native callback retained write authority")
					}
					_, err := runtime.Invoke(ctx, "thread:interaction-respond", []json.RawMessage{raw(map[string]string{"threadId": ownerIDs[0], "executionId": oldExec, "interactionId": "approval", "actionId": "approve"})})
					if err == nil || !strings.Contains(err.Error(), "read-only") {
						t.Fatalf("an approval targeting the archived owner did not stop at its owner: %v", err)
					}
				}
				reply := fmt.Sprintf("Talk-%d-%s", segment, marker)
				talk := tool("talk")
				call := plugin.ToolCall{ExecutionID: first.exec, CallID: "talk", DeliveryKey: "talk", Arguments: raw(map[string]string{"text": reply})}
				for range 2 {
					_, err = talk.Execute(ctx, call)
					check(err)
				}
				if segment == 0 {
					oldTool, oldExec = talk, first.exec
					err := selectHandoffProfile(ctx, runtime, "peer-b", "")
					var public *model.Error
					if !errors.As(err, &public) || public.Code != "MOKU_HARNESS_BUSY" {
						t.Fatalf("busy save: %v", err)
					}
					create := tool("create_thread")
					call := plugin.ToolCall{CallID: "dispatch", ExecutionID: first.exec, DeliveryKey: "dispatch", Arguments: raw(map[string]any{"prompt": "private-dispatch-arguments", "target": map[string]any{"peer-a": map[string]any{}}, "worktree": false})}
					result, err := create.Execute(ctx, call)
					check(err)
					mirror, err := create.Execute(ctx, call)
					check(err)
					if string(result) != string(mirror) {
						t.Fatal("identical dispatch changed receipt")
					}
					var created struct{ ThreadID, ExecutionID string }
					check(json.Unmarshal(result, &created))
					if created.ThreadID == "" || created.ExecutionID == "" {
						t.Fatalf("missing child: %s", result)
					}
					childID, childExec = created.ThreadID, created.ExecutionID
					_, err = tool("send_to_thread").Execute(ctx, plugin.ToolCall{CallID: "rejected", DeliveryKey: "rejected", ExecutionID: first.exec, Arguments: raw(map[string]any{"target": []string{"missing-target"}, "prompt": "private-dispatch-arguments"})})
					check(err)
					// Some Alpha transcripts carried only the old flat result. An interrupted
					// dispatch has no positive delivery evidence. A validation failure has a
					// definite outcome. Neither supplies fresh work or successful speech.
					check(runtime.UpdateThread(ctx, first.owner, func(record *model.ThreadRecord) error {
						now := time.Now().UnixMilli()
						for _, op := range []map[string]any{
							{"id": "alpha-interrupted", "name": "create_thread", "isError": true, "result": map[string]string{"error": "Chief runtime restarted before the tool completed"}},
							{"id": "invalid-dispatch", "name": "send_to_thread", "isError": true, "callerError": true, "result": map[string]string{"error": "invalid request"}},
							{"id": "invalid-talk", "name": "talk", "isError": true, "arguments": map[string]string{"text": "failed-talk-secret"}, "result": map[string]bool{"ok": false}},
						} {
							op["type"], op["executionId"], op["createdAt"], op["completedAt"] = "tool-operation", first.exec, now, now
							record.Transcript = append(record.Transcript, raw(op))
						}
						// Alpha's admitted user rows can predate execution IDs and resend payloads.
						record.Transcript = append(record.Transcript, raw(map[string]any{
							"type": "message", "id": "old-admitted", "role": "user", "status": "complete", "createdAt": now, "content": legacyInput,
							"attachments": []map[string]string{{"id": "private-alpha-file", "name": "older-brief.pdf", "path": "/private-alpha-file/doc.pdf"}},
						}))
						return nil
					}))
				}
				synctest.Wait()
				time.Sleep(2 * time.Second) // Let the ordinary child completion reach its original Chief owner.
				synctest.Wait()
				check(first.native.finish(ctx))
				synctest.Wait()
				previous = append(previous, request, reply)
				if segment == 0 {
					previous = append(previous, legacyInput)
				}
				page, err := runtime.ReadThreadContent(ctx, first.owner, transport.ContentScope{Kind: "moku-conversation"}, nil)
				check(err)
				for _, word := range previous {
					if !strings.Contains(string(page.Value), word) {
						t.Fatalf("public conversation lost %s", word)
					}
				}
				if segment == 1 {
					check(selectHandoffProfile(ctx, runtime, id, "changed-model"))
					msg := "Same-native-" + marker
					check(co.Submit(ctx, moku.SubmitRequest{Input: model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: msg}}}}))
					synctest.Wait()
					sends := bus.snapshot()
					same := sends[len(sends)-1]
					if same.owner != first.owner || model.IsNull(same.prior) || same.history != nil || !strings.Contains(string(same.profile), "changed-model") {
						t.Fatal("model-only change lost native continuity or repeated handoff")
					}
					check(same.native.finish(ctx))
					synctest.Wait()
					previous = append(previous, msg)
				}
			}
			records, err := runtime.Threads()
			check(err)
			ordinary := 0
			for _, record := range records {
				if !record.Moku && !record.MokuHistory {
					ordinary++
				}
			}
			if ordinary != 1 {
				t.Fatalf("handoff created %d ordinary threads", ordinary)
			}
			if _, err := files.Preview(ctx, ownerIDs[0], attachment.ID); err != nil {
				t.Fatalf("old attachment owner lost its file: %v", err)
			}
			if clearChief {
				_, err = runtime.Invoke(ctx, "moku:clear", nil)
				check(err)
			} else {
				check(runtime.ClearHistory(ctx))
			}
			check(selectHandoffProfile(ctx, runtime, "peer-b", ""))
			bus.mu.Lock()
			bus.failOpen = true
			bus.mu.Unlock()
			failedFile, err := files.StageStream(ctx, "never-sent.png", int64(len(image)), fmt.Sprintf("%x", sha256.Sum256(image)), bytes.NewReader(image))
			check(err)
			before := len(bus.snapshot())
			check(co.Submit(ctx, moku.SubmitRequest{Input: model.AgentInput{Parts: []model.AgentInputPart{
				{Kind: "text", Text: "never-sent-private-input"}, {Kind: "image", File: &model.InputFile{ID: failedFile.ID}},
			}}}))
			records, err = runtime.Threads()
			check(err)
			i := slices.IndexFunc(records, func(r model.ThreadRecord) bool { return r.Moku })
			if i == -1 {
				t.Fatal("startup failure lost its Chief owner")
			}
			old := records[i]
			if len(bus.snapshot()) != before || !model.IsNull(old.SessionState) || len(old.Transcript) == 0 {
				t.Fatal("startup failure did not leave a host-only conversation")
			}
			_, err = files.Preview(ctx, old.ID, failedFile.ID)
			check(err)
			bus.mu.Lock()
			bus.failOpen, bus.namespace = false, "another-account"
			bus.mu.Unlock()
			check(co.Submit(ctx, moku.SubmitRequest{Input: model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: "new epoch"}}}}))
			synctest.Wait()
			sends := bus.snapshot()
			fresh := sends[len(sends)-1]
			if fresh.owner == old.ID || fresh.history != nil || !model.IsNull(fresh.prior) {
				t.Fatal("fresh owner inherited cleared history, a failed input or its native identity")
			}
			if _, err = files.Preview(ctx, fresh.owner, failedFile.ID); err == nil {
				t.Fatal("new account inherited the startup-failure attachment")
			}
		})
	})
}
