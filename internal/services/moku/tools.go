package moku

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
)

var talkLineBreak = regexp.MustCompile(`\r\n|[\n\r\v\f\x{85}\x{2028}\x{2029}]`)

func (c *Coordinator) accountUsageReader(id string) plugin.AccountUsageReader {
	if c.config.HarnessEnabled != nil && !c.config.HarnessEnabled(id) {
		return nil
	}
	reader, _ := c.config.Harnesses[id].(plugin.AccountUsageReader)
	return reader
}

func (c *Coordinator) tools(owner string, description ThreadCreationDescription) []plugin.ToolBinding {
	c.mu.Lock()
	generation := c.generation
	c.mu.Unlock()
	var usageHarnessIDs []string
	for _, id := range c.harnessOrder() {
		if c.accountUsageReader(id) != nil {
			usageHarnessIDs = append(usageHarnessIDs, id)
		}
	}
	bindings := ToolSchemas(description, usageHarnessIDs)
	for index := range bindings {
		binding := bindings[index]
		validate := model.NewJSONSchemaValidator(binding.InputSchema)
		bindings[index].Execute = func(ctx context.Context, call plugin.ToolCall) (json.RawMessage, error) {
			ctx, finish, err := c.begin(ctx)
			if err != nil {
				return nil, err
			}
			defer finish()
			c.mu.Lock()
			stale := c.generation != generation
			c.mu.Unlock()
			record, err := c.current()
			if err != nil {
				return nil, err
			}
			if record.ID != owner {
				return nil, errors.New("Chief tool belongs to a replaced Thread")
			}
			if len(call.Arguments) > 8*1024*1024 || !json.Valid(call.Arguments) {
				return nil, errors.New("Chief tool arguments must be bounded JSON")
			}
			arguments, err := normalizeToolArguments(binding.InputSchema, call.Arguments)
			if err != nil {
				return nil, err
			}
			execution := record.Observation.LatestExecution
			origin := call.ExecutionID
			if origin == "" && execution != nil {
				origin = execution.ExecutionID
			}
			identity, err := nativeToolIdentity(owner, origin, call.DeliveryKey, binding.Name, arguments)
			if err != nil {
				return nil, err
			}
			if stale || execution == nil || execution.Terminal() || origin != execution.ExecutionID {
				// An old native registration may read its own saved reply. It
				// cannot acquire fresh tool authority from a successor execution.
				if call.ExecutionID != "" {
					saved, found, err := identity.lookup(&record)
					if err != nil {
						return nil, err
					}
					if found {
						return saved.reply()
					}
				}
				if stale {
					return nil, errors.New("Chief tool belongs to a retired settings generation")
				}
				return nil, errors.New("Chief tool has no active execution")
			}
			c.mu.Lock()
			scope, ok := c.scopes[execution.ExecutionID]
			stale = c.generation != generation
			c.mu.Unlock()
			if !ok || stale || scope.threadID != owner {
				return nil, errors.New("Chief tool has no active execution scope")
			}
			if err = scope.ctx.Err(); err != nil {
				return nil, err
			}
			linked, cancel := context.WithCancel(ctx)
			stop := context.AfterFunc(scope.ctx, cancel)
			defer func() { stop(); cancel() }()
			if err = linked.Err(); err != nil {
				return nil, err
			}
			return c.invokeTool(linked, owner, execution.ExecutionID, binding.Name, call, identity, arguments, validate, description)
		}
	}
	return bindings
}

func toolErrorMessage(err error) string {
	message := err.Error()
	return message[:min(len(message), 8192)]
}

func toolText(raw any, key string, max int) (string, error) {
	value, ok := raw.(string)
	value = strings.TrimSpace(value)
	if !ok || value == "" || model.UTF16Length(value) > max || strings.ContainsRune(value, 0) {
		return "", fmt.Errorf("%s 无效", key)
	}
	return value, nil
}

// toolInvocationFailure keeps an internal failure internal: when recording the
// result failed too, the tool call is a Harness fault even if the invocation
// itself carried a caller-correctable error, so the marker is flattened away.
func toolInvocationFailure(invokeErr, recordErr error) error {
	switch {
	case recordErr == nil:
		return invokeErr
	case invokeErr == nil:
		return recordErr
	default:
		return fmt.Errorf("%v; Chief tool record failed: %w", invokeErr, recordErr)
	}
}
func (c *Coordinator) executeTool(ctx context.Context, name string, raw json.RawMessage, targetIDs []string, description ThreadCreationDescription) (result json.RawMessage, err error) {
	defer func() {
		if recover() != nil {
			result = nil
			err = errors.New("Chief tool handler failed")
		}
	}()
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	object, err := model.DecodeObject(raw)
	if err != nil {
		return nil, err
	}
	getText := func(key string, max int) (string, error) {
		return toolText(object[key], key, max)
	}
	encode := func(value any) (json.RawMessage, error) { return json.Marshal(value) }
	switch name {
	case "read_account_usage":
		id, _ := object["harnessId"].(string)
		reader := c.accountUsageReader(id)
		if reader == nil {
			return nil, plugin.CallerError(fmt.Errorf("Account usage is unavailable for Harness %q", id))
		}
		return reader.ReadAccountUsage(ctx, c.config.Workspace)
	case "grep_threads":
		if c.config.GrepThreads == nil {
			return nil, errors.New("grep_threads unavailable")
		}
		value, err := c.config.GrepThreads(ctx, raw)
		if err != nil {
			return nil, err
		}
		return encode(value)
	case "list_threads":
		threads, err := c.config.OrdinaryThreadSummaries(ctx)
		if err != nil {
			return nil, err
		}
		return ListThreads(threads, raw)
	case "create_thread":
		target, err := ParseCreateRequest(raw)
		if err != nil {
			return nil, plugin.CallerError(err)
		}
		input := textInput(target.Prompt)
		var role *model.TaskRole
		if target.RoleID != "" {
			settings, _, err := c.config.Settings()
			if err != nil {
				return nil, err
			}
			saved, found := settings.Moku.TaskRoleByID(target.RoleID)
			if !found {
				return nil, plugin.CallerError(fmt.Errorf("Task role %q has been removed. Check Task Orchestration before dispatching", target.RoleID))
			}
			role = &saved
			target.HarnessID, target.Options = role.HarnessID, role.Options
			if role.Instructions != "" {
				input.Parts = append(input.Parts, model.AgentInputPart{Kind: "text", Text: "Task role instructions:\n" + role.Instructions})
			}
		}
		resolve := func(ctx context.Context, cwd string) (json.RawMessage, error) {
			h, settings, err := c.target(ctx, target, role, description)
			if err != nil {
				return nil, err
			}
			defaults, err := h.Settings().DefaultThread(settings)
			if err != nil {
				return nil, err
			}
			resolved, err := h.Settings().ResolveThread(ctx, plugin.ResolveSettingsRequest{Merged: defaults, Requested: target.Options, Cwd: cwd, Dispatch: true})
			if err != nil && ctx.Err() == nil {
				return nil, plugin.CallerError(err)
			}
			return resolved, err
		}
		if c.config.CreateThread == nil {
			return nil, errors.New("Chief thread creation unavailable")
		}
		var worktree *model.WorktreeOptions
		if target.Worktree != nil && *target.Worktree {
			worktree = &model.WorktreeOptions{Enabled: target.Worktree, Name: target.WorktreeName}
		}
		created, err := c.config.CreateThread(ctx, CreateThreadRequest{HarnessID: target.HarnessID, Input: input, Cwd: target.Cwd, ResolveSettings: resolve, Worktree: worktree, TaskRole: role})
		receipt, recordErr := c.finishTarget(ctx, created.Record.ID, created.Execution, err)
		if recordErr != nil {
			return nil, recordErr
		}
		if err != nil {
			if receipt.Status == model.ToolAccepted {
				return encode(receipt.Result())
			}
			if receipt.ThreadID != "" {
				identity := "thread " + receipt.ThreadID
				if receipt.ExecutionID != "" {
					identity += " execution " + receipt.ExecutionID
				}
				return nil, plugin.CallerError(fmt.Errorf("%s was created; check its state before retrying dispatch: %w", identity+" (receipt "+receipt.ReceiptID+")", err))
			}
			return nil, err
		}
		result := receipt.Result()
		result["workspace"] = publicWorkspace(created.Record)
		result["acknowledgement"] = created.Acknowledgement
		result["hint"] = ThreadNotificationHint
		if created.WorktreeName != "" {
			result["worktreeName"] = created.WorktreeName
			result["worktreeNameAdjusted"] = created.WorktreeNameAdjusted
			if created.WorktreeNameNotice != "" {
				result["notice"] = created.WorktreeNameNotice
			}
		}
		return encode(result)
	case "remove_worktree":
		id := object["threadId"].(string) // validated by the binding's closed schema
		if c.config.RemoveWorktree == nil {
			return nil, errors.New("managed worktree removal unavailable")
		}
		root, err := c.config.RemoveWorktree(ctx, id)
		if err != nil {
			return nil, err
		}
		return encode(map[string]any{"ok": true, "threadId": id, "absentRoot": root})
	case "interrupt_thread":
		var request struct {
			ThreadIDs []string `json:"threadIds"`
		}
		if err := json.Unmarshal(raw, &request); err != nil {
			return nil, err
		}
		type interruptResult struct {
			ThreadID string                   `json:"threadId"`
			OK       bool                     `json:"ok"`
			Status   model.CancellationStatus `json:"status,omitempty"`
			Error    string                   `json:"error,omitempty"`
		}
		results := make([]interruptResult, 0, len(request.ThreadIDs))
		ok := true
		for _, id := range request.ThreadIDs {
			item := interruptResult{ThreadID: id}
			if interrupt := c.config.InterruptThreadFromMokuTool; interrupt != nil {
				result, err := interrupt(ctx, id)
				switch {
				case err != nil:
					item.Error = err.Error()
				case result.Status == model.CancellationCancelled:
					item.Status, item.OK = result.Status, true
				case result.Status == model.CancellationStale:
					item.Status = result.Status
					item.Error = "There is no work to stop or a stop is already in progress."
				default:
					item.Error = "Runtime returned an unknown stop outcome."
				}
			} else {
				item.Error = "Thread interrupt unavailable"
			}
			ok = ok && item.OK
			results = append(results, item)
		}
		return encode(map[string]any{"ok": ok, "results": results})
	case "send_to_thread":
		return c.sendToThread(ctx, object, targetIDs)
	case "get_thread_status", "ask_thread":
		id, err := getText("threadId", 128)
		if err != nil {
			return nil, err
		}
		record, err := c.ordinaryThread(id)
		if err != nil {
			return nil, err
		}
		switch name {
		case "get_thread_status":
			return encode(map[string]any{"ok": true, "thread": publicThread(record)})
		case "ask_thread":
			question, err := getText("question", 1_000_000)
			if err != nil {
				return nil, err
			}
			if c.config.AskThread == nil {
				return nil, errors.New("Thread history question unavailable")
			}
			answer, err := c.config.AskThread(ctx, id, question)
			if err != nil {
				return nil, err
			}
			return encode(map[string]any{"ok": true, "threadId": id, "answer": answer})
		}
	case "talk":
		original := object["text"].(string) // The tool schema validates type and code-point length.
		if strings.TrimFunc(original, func(r rune) bool { return r == '\u0085' || mokuWhitespace(r) }) == "" || strings.ContainsRune(original, 0) {
			return nil, plugin.CallerError(errors.New("talk 的 text 必须包含非空白内容，且不能包含 NUL"))
		}
		if len(talkLineBreak.FindAllStringIndex(original, talkTextMaxLineBreaks+1)) > talkTextMaxLineBreaks {
			return nil, plugin.CallerError(fmt.Errorf("talk 的 text 最多允许 %d 处手动换行；请减少换行后重试", talkTextMaxLineBreaks))
		}
		return encode(map[string]any{"ok": true})
	}
	return nil, errors.New("Unknown Chief tool")
}

func (c *Coordinator) ordinaryThread(id string) (model.ThreadRecord, error) {
	record, err := c.config.Thread(id)
	if err != nil {
		return model.ThreadRecord{}, err
	}
	if record.Moku || record.MokuHistory {
		return model.ThreadRecord{}, errors.New("Chief tools may only target ordinary Agent Threads")
	}
	return record, nil
}

// Validate every target before the first handoff. Repeated IDs share the
// first slot even when delivery fails or the caller cancels.
func sendTargetIDs(arguments map[string]any) ([]string, error) {
	targets, batch := arguments["target"].([]any)
	if !batch {
		id, err := toolText(arguments["threadId"], "threadId", 128)
		return []string{id}, err
	}
	ids := make([]string, 0, len(targets))
	seen := make(map[string]bool, len(targets))
	for _, target := range targets {
		id, err := toolText(target, "target", 128)
		if err != nil {
			return nil, plugin.CallerError(err)
		}
		if !seen[id] {
			ids = append(ids, id)
			seen[id] = true
		}
	}
	return ids, nil
}

func (c *Coordinator) sendToThread(ctx context.Context, arguments map[string]any, ids []string) (json.RawMessage, error) {
	prompt, err := toolText(arguments["prompt"], "prompt", ToolInputMaxCharacters)
	_, batch := arguments["target"].([]any)
	if err != nil {
		if batch {
			err = plugin.CallerError(err)
		}
		return nil, err
	}
	ref, _ := model.ChiefToolTargetFrom(ctx)
	results := make([]map[string]any, 0, len(ids))
	ok := true
	for index, id := range ids {
		ref.Index = index
		targetCtx := ref.Context(ctx)
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		var sent SendResult
		_, err := c.ordinaryThread(id)
		if err == nil {
			if c.config.SendThread == nil {
				err = errors.New("Thread send unavailable")
			} else {
				sent, err = c.config.SendThread(targetCtx, id, textInput(prompt))
			}
		}
		receipt, recordErr := c.finishTarget(targetCtx, id, sent, err)
		if recordErr != nil {
			return nil, recordErr
		}
		result := receipt.Result()
		if receipt.Status == model.ToolAccepted {
			result["hint"] = ThreadNotificationHint
			if !batch {
				// The single-Thread form has a fixed flat acknowledgement.
				delete(result, "status")
				delete(result, "receiptId")
			}
		} else {
			ok = false
			if err == nil {
				err = errors.New("Chief input was not acknowledged")
			}
			err = fmt.Errorf("%w (receipt %s, %s)", err, receipt.ReceiptID, receipt.Status)
			if !batch {
				return nil, err
			}
			result["error"] = toolErrorMessage(err)
		}
		if !batch {
			return json.Marshal(result)
		}
		results = append(results, result)
	}
	return json.Marshal(map[string]any{"ok": ok, "results": results})
}

func (c *Coordinator) target(ctx context.Context, request CreateRequest, role *model.TaskRole, description ThreadCreationDescription) (plugin.Harness, json.RawMessage, error) {
	settings, _, err := c.config.Settings()
	if err != nil {
		return nil, nil, err
	}
	id := request.HarnessID
	if role != nil {
		current, found := settings.Moku.TaskRoleByID(role.ID)
		if !found || !role.Equal(current) {
			return nil, nil, plugin.CallerError(fmt.Errorf("Task role %q changed during dispatch. Check its current settings and retry", role.Name))
		}
	}
	if !slices.Contains(settings.Moku.TargetHarnessIDs, id) || !slices.Contains(description.TargetHarnessIDs, id) {
		return nil, nil, plugin.CallerError(fmt.Errorf("Harness is absent from the current Thread creation schema: %s", id))
	}
	if _, restricted := settings.Moku.ModelAllowlists[id]; restricted {
		choice := optionModel(request.Options)
		if !settings.Moku.AllowsDispatchModel(id, choice) {
			if role != nil {
				return nil, nil, plugin.CallerError(fmt.Errorf("Task role %q uses a model outside the allowlist for %s. Edit the role or allowed models in Task Orchestration", role.Name, id))
			}
			return nil, nil, plugin.CallerError(fmt.Errorf("Model %q (provider %q) is outside the allowlist for %s. Select an allowed model in Task Orchestration", choice.Model, choice.Provider, id))
		}
	}
	if c.config.HarnessEnabled != nil && !c.config.HarnessEnabled(id) {
		return nil, nil, plugin.CallerError(errors.New("Chief Target Harness is disabled"))
	}
	harness := c.config.Harnesses[id]
	if harness == nil {
		return nil, nil, plugin.CallerError(fmt.Errorf("Unknown Harness %s", id))
	}
	merged := mergedSettings(settings, id, false)
	// The native adapter receives the request in the actual destination workspace.
	if err := ctx.Err(); err != nil {
		return nil, nil, err
	}
	return harness, merged, nil
}
