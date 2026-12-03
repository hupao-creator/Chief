package runtime_test

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/platform/transport"
	"github.com/hupao-creator/Chief/internal/services/moku"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

type toolCrashCase struct {
	Position int
	Cut      string
	Owner    string
	Targets  []string
}

const toolCrashRoot = "CHIEF_PBT_TOOL_CRASH_ROOT"
const toolCrashExit = 86

type toolCrashPeer struct {
	dispatchChiefPeer
	cut    string
	target string
}

func (p *toolCrashPeer) Open(ctx context.Context, o plugin.OpenContext) (plugin.Handle, error) {
	if o.Injection != nil {
		return p.injectedToolPeer.Open(ctx, o)
	}
	return &toolCrashHandle{&handle{open: o, ctx: ctx}, p}, nil
}

type toolCrashHandle struct {
	*handle
	peer *toolCrashPeer
}

func (h *toolCrashHandle) Send(ctx context.Context, q plugin.SendRequest) error {
	if h.open.ThreadID == h.peer.target && h.peer.cut == "before-ack" {
		// The deterministic peer has written its input before calling Admitted.
		q.Admitted = func() error { os.Exit(toolCrashExit); return nil }
	}
	return h.handle.Send(ctx, q)
}

func runChiefToolCrashChild(t *testing.T, root string) {
	t.Helper()
	check := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	data, err := os.ReadFile(filepath.Join(root, "case.json"))
	check(err)
	var plan toolCrashCase
	check(json.Unmarshal(data, &plan))
	ctx := context.Background()
	db, err := store.Open(filepath.Join(root, "state.sqlite"))
	check(err)
	p := &toolCrashPeer{}
	hs := map[string]plugin.Harness{"fixture": p}
	r, err := core.New(ctx, core.Config{Store: db, Harnesses: hs, DataDir: root, DefaultCwd: root})
	check(err)
	owner, err := r.EnsureMokuThread(ctx, "fixture", nil, root)
	check(err)
	plan.Owner = owner.ID
	for range 3 {
		v, err := create(r)
		check(err)
		plan.Targets = append(plan.Targets, v.Record.ID)
	}
	check(os.WriteFile(filepath.Join(root, "case.json"), raw(plan), 0600))
	p.target, p.cut = plan.Targets[plan.Position], plan.Cut
	cfg := chiefToolConfiguration(r, root, hs)
	cfg.SendThread = func(ctx context.Context, id string, input model.AgentInput) (moku.SendResult, error) {
		if id == p.target && p.cut == "before-send" {
			os.Exit(toolCrashExit)
		}
		result, err := r.SendThread(ctx, id, input)
		if id == p.target && p.cut == "after-ack" && err == nil {
			os.Exit(toolCrashExit)
		}
		return result, err
	}
	c, err := moku.New(cfg)
	check(err)
	check(c.Start(ctx, plugin.RuntimeStartContext{}))
	check(c.Submit(ctx, moku.SubmitRequest{Input: model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: "delegate"}}}}))
	for _, tool := range p.tools.Bindings {
		if tool.Name == "send_to_thread" {
			_, err := tool.Execute(ctx, plugin.ToolCall{DeliveryKey: "native-batch", Arguments: raw(map[string]any{"target": plan.Targets, "prompt": "follow-up"})})
			check(err)
		}
	}
	t.Fatal("target did not reach its crash boundary")
}

// PBT-MOKU-TOOL-INTERRUPTION: internal/services/moku/README.md#native-tool-delivery-and-target-receipts
func TestChiefToolInterruptionProperties(t *testing.T) {
	if root := os.Getenv(toolCrashRoot); root != "" {
		runChiefToolCrashChild(t, root)
		return
	}
	rapidcheck.Check(t, func(t *rapid.T) {
		check := func(err error) {
			t.Helper()
			if err != nil {
				t.Fatal(err)
			}
		}
		plan := toolCrashCase{Position: rapid.IntRange(0, 2).Draw(t, "target"), Cut: rapid.SampledFrom([]string{"before-send", "before-ack", "after-ack"}).Draw(t, "cut")}
		root, err := os.MkdirTemp("", "chief-tool-crash-")
		check(err)
		defer os.RemoveAll(root)
		file := filepath.Join(root, "case.json")
		check(os.WriteFile(file, raw(plan), 0600))
		ctx := context.Background()
		child := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestChiefToolInterruptionProperties$")
		child.Env = append(os.Environ(), toolCrashRoot+"="+root)
		output, err := child.CombinedOutput()
		var exit *exec.ExitError
		if !errors.As(err, &exit) || exit.ExitCode() != toolCrashExit {
			t.Fatalf("child did not exit at the cut: %v %s", err, output)
		}
		data, err := os.ReadFile(file)
		check(err)
		check(json.Unmarshal(data, &plan))
		db, err := store.Open(filepath.Join(root, "state.sqlite"))
		check(err)
		defer db.Close()
		r, err := core.New(ctx, core.Config{Store: db, Harnesses: map[string]plugin.Harness{"fixture": &toolCrashPeer{}}, DataDir: root, DefaultCwd: root})
		check(err)
		defer r.Close(ctx)
		page, err := r.ReadThreadContent(ctx, plan.Owner, transport.ContentScope{Kind: "moku-conversation"}, nil)
		check(err)
		var view struct {
			Messages []struct{ TargetReceipts []model.ChiefToolTarget }
		}
		check(json.Unmarshal(page.Value, &view))
		var receipts []model.ChiefToolTarget
		for _, m := range view.Messages {
			receipts = append(receipts, m.TargetReceipts...)
		}
		if len(receipts) != len(plan.Targets) {
			t.Fatalf("lost target receipts: %s", page.Value)
		}
		for i, rec := range receipts {
			want, count := model.ToolNotCalled, 1
			if i < plan.Position || i == plan.Position && plan.Cut == "after-ack" {
				want, count = model.ToolAccepted, 2
			}
			if i == plan.Position && plan.Cut == "before-ack" {
				want, count = model.ToolUncertain, 2
			}
			var record model.ThreadRecord
			found, err := db.Snapshot().Get("thread:"+plan.Targets[i], &record)
			check(err)
			var native state
			check(json.Unmarshal(record.SessionState, &native))
			if !found || rec.ReceiptID == "" || rec.ThreadID != record.ID || rec.Status != want || len(native.Messages) != count {
				t.Fatalf("target %d: %+v, native %v", i, rec, native.Messages)
			}
			if want != model.ToolNotCalled && rec.ExecutionID != native.Observation.LatestExecution.ExecutionID {
				t.Fatalf("lost execution on target %d", i)
			}
		}
	})
}
