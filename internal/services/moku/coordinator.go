package moku

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"reflect"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/platform/diagnostics"
)

type executionScope struct {
	threadID string
	ctx      context.Context
	cancel   context.CancelFunc
}
type userAdmission struct {
	cancel context.CancelFunc
}
type coordinatorEvent struct {
	record     *model.ThreadRecord
	diagnostic string
	userAction *plugin.LifecycleEvent
	lifetime   context.Context
}
type Coordinator struct {
	toolFlights            sync.Map // keyed by native delivery within a Chief execution
	lifecycleMu            sync.Mutex
	config                 Configuration
	mu                     sync.Mutex
	queue                  admissionQueue
	voice                  *voiceCall
	running                bool
	stopping               bool
	ctx                    context.Context
	cancel                 context.CancelFunc
	generation             uint64
	id                     string
	applied                *SessionConfiguration
	dispatchExecution      string
	dispatchContent        string
	injection              *plugin.Injection
	cleanupFailure         error
	admissions             map[*userAdmission]bool
	scopes                 map[string]executionScope
	scopeRevision          int64
	observed               map[string]string
	events                 []coordinatorEvent
	eventWake              chan struct{}
	workers                sync.WaitGroup
	unsubscribe            func()
	unsubscribeDiagnostics func()
	unsubscribeUserActions func()
	refreshWake            chan struct{}
	runContext             []plugin.ContextEntry
	runContextGeneration   uint64
}

func New(config Configuration) (*Coordinator, error) {
	if config.Settings == nil || config.Threads == nil || config.OrdinaryThreadSummaries == nil || config.Thread == nil || config.UpdateThread == nil || config.EnsureSession == nil || config.ReplaceSession == nil || config.OpenSession == nil || config.CloseSession == nil || config.SendSession == nil || config.SubscribeCommitted == nil {
		return nil, errors.New("Chief requires complete durable session capabilities")
	}
	if config.Workspace == "" {
		return nil, errors.New("Chief requires an isolated runtime workspace")
	}
	c := &Coordinator{config: config, admissions: make(map[*userAdmission]bool), scopes: make(map[string]executionScope), observed: make(map[string]string)}
	return c, nil
}
func (c *Coordinator) Start(ctx context.Context, start plugin.RuntimeStartContext) error {
	c.lifecycleMu.Lock()
	defer c.lifecycleMu.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	c.mu.Lock()
	if c.running {
		c.mu.Unlock()
		return nil
	}
	if c.stopping || c.cleanupFailure != nil {
		c.mu.Unlock()
		return errors.New("Chief cleanup must finish before restarting")
	}
	c.ctx, c.cancel = context.WithCancel(ctx)
	c.running = true
	c.generation++
	c.eventWake = make(chan struct{}, 1)
	c.refreshWake = make(chan struct{}, 1)
	c.events = nil
	c.id = ""
	c.scopeRevision = 0
	c.observed = make(map[string]string)
	c.applied = nil
	c.injection = nil
	c.runContext = nil
	c.runContextGeneration = c.generation
	c.mu.Unlock()
	records, err := c.config.Threads()
	if err != nil {
		c.mu.Lock()
		c.running = false
		c.cancel()
		c.mu.Unlock()
		return err
	}

	var shellConfiguration *SessionConfiguration
	foundMoku := false
	for _, record := range records {
		if record.Moku {
			foundMoku = true
			break
		}
	}
	if !foundMoku {
		settings, revision, loadErr := c.config.Settings()
		if loadErr == nil {
			host := ""
			ids := c.harnessOrder()
			for _, id := range ids {
				h := c.config.Harnesses[id]
				if h.Descriptor().SupportsRole(plugin.ChiefHostRole) {
					if c.config.HarnessEnabled == nil || c.config.HarnessEnabled(id) {
						host = id
						break
					}
					// A disabled host may own the empty shell until setup.
					if host == "" {
						host = id
					}
				}
			}
			if host == "" {
				loadErr = errors.New("no registered Chief Host Harness")
			} else {
				configuration := SessionConfiguration{Unapplied: true, HarnessID: host, Settings: json.RawMessage(`{}`), AppliedSettings: settings, SettingsRevision: revision, Cwd: c.config.Workspace}
				shell, createErr := c.config.EnsureSession(ctx, configuration)
				loadErr = createErr
				if createErr == nil {
					records = append(records, shell)
					shellConfiguration = &configuration
				}
			}
		}
		if loadErr != nil {
			c.mu.Lock()
			c.running = false
			c.cancel()
			c.mu.Unlock()
			return loadErr
		}
	}
	for _, record := range records {
		if record.Moku {
			if err = c.settleStaleTranscript(ctx, record); err != nil {
				c.mu.Lock()
				c.running = false
				c.cancel()
				c.mu.Unlock()
				return err
			}
		}
	}
	c.mu.Lock()
	c.applied = shellConfiguration
	for _, record := range records {
		if record.MokuHistory {
			continue
		}
		if record.Moku {
			c.id = record.ID
			c.scopeRevision = record.Revision
		} else if c.config.PendingDeliveries != nil && c.config.SendDelivery != nil {
			continue
		}
		if e := record.Observation.LatestExecution; e != nil && e.Terminal() {
			c.observed[record.ID] = e.ExecutionID + ":" + e.Status
		}
	}
	c.mu.Unlock()
	if c.config.SubscribeUserThreadActions != nil && (c.config.PendingDeliveries == nil || c.config.SendDelivery == nil) {
		lifetime := c.ctx
		c.unsubscribeUserActions, err = c.config.SubscribeUserThreadActions(lifetime, func(event plugin.LifecycleEvent) {
			c.enqueueEvent(coordinatorEvent{userAction: &event, lifetime: lifetime})
		})
		if err != nil {
			c.mu.Lock()
			c.running = false
			c.cancel()
			c.mu.Unlock()
			return err
		}
	}
	c.unsubscribe = c.config.SubscribeCommitted(c.committed)
	if c.config.SubscribeDiagnostics != nil {
		c.unsubscribeDiagnostics = c.config.SubscribeDiagnostics(func(message string) { c.enqueueEvent(coordinatorEvent{diagnostic: message}) })
	}
	c.launch(func(ctx context.Context) { c.eventsLoop(ctx) })
	if c.config.PendingDeliveries != nil && c.config.SendDelivery != nil {
		c.launch(c.deliveryLoop)
	}
	if c.config.SubscribeDispatchOptions != nil && c.config.SteerDispatchOptions != nil {
		c.launch(c.watchDispatchOptions)
	}
	c.launch(func(ctx context.Context) { c.refreshLoop(ctx) })
	if start.Reason == "startup" {
		c.launch(func(ctx context.Context) {
			if err := c.queue.Lock(ctx); err != nil {
				return
			}
			defer c.queue.Unlock()
			// Only surviving work needs native recovery. A dormant Chief keeps
			// its existing owner until it receives its next eligible input.
			_, _ = c.ensurePrepared(ctx, false)
		})
	}
	return nil
}
func (c *Coordinator) Stop(ctx context.Context) error {
	c.lifecycleMu.Lock()
	defer c.lifecycleMu.Unlock()
	c.mu.Lock()
	if !c.running && !c.stopping {
		err := c.cleanupFailure
		c.mu.Unlock()
		return err
	}
	c.running = false
	c.stopping = true
	if c.cancel != nil {
		c.cancel()
	}
	for admission := range c.admissions {
		admission.cancel()
	}
	for _, scope := range c.scopes {
		scope.cancel()
	}
	c.scopes = make(map[string]executionScope)
	c.mu.Unlock()
	if c.unsubscribe != nil {
		c.unsubscribe()
		c.unsubscribe = nil
	}
	if c.unsubscribeDiagnostics != nil {
		c.unsubscribeDiagnostics()
		c.unsubscribeDiagnostics = nil
	}
	if c.unsubscribeUserActions != nil {
		c.unsubscribeUserActions()
		c.unsubscribeUserActions = nil
	}
	done := make(chan struct{})
	go func() { c.workers.Wait(); close(done) }()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-done:
	}
	if err := c.queue.Lock(ctx); err != nil {
		return err
	}
	defer c.queue.Unlock()
	c.mu.Lock()
	id := c.id
	c.mu.Unlock()
	var closeErr error
	if id != "" {
		closeErr = c.config.CloseSession(ctx, id)
	}
	c.mu.Lock()
	c.injection = nil
	c.stopping = false
	c.cleanupFailure = errors.Join(c.cleanupFailure, closeErr)
	c.mu.Unlock()
	return closeErr
}
func (c *Coordinator) launch(run func(context.Context)) bool {
	c.mu.Lock()
	if !c.running || c.ctx.Err() != nil {
		c.mu.Unlock()
		return false
	}
	ctx := c.ctx
	c.workers.Add(1)
	c.mu.Unlock()
	go func() { defer c.workers.Done(); run(ctx) }()
	return true
}
func (c *Coordinator) begin(ctx context.Context) (context.Context, func(), error) {
	if err := ctx.Err(); err != nil {
		return nil, nil, err
	}
	c.mu.Lock()
	if !c.running || c.cleanupFailure != nil || c.ctx.Err() != nil {
		c.mu.Unlock()
		return nil, nil, errors.New("Chief participant is not running")
	}
	service := c.ctx
	c.workers.Add(1)
	c.mu.Unlock()
	linked, cancel := context.WithCancel(ctx)
	stop := context.AfterFunc(service, cancel)
	if service.Err() != nil {
		cancel()
	}
	return linked, func() { stop(); cancel(); c.workers.Done() }, nil
}
func (c *Coordinator) Invoke(ctx context.Context, channel string, args []json.RawMessage) (any, error) {
	switch channel {
	case "moku:resend":
		var target failureTarget
		if len(args) != 1 {
			return nil, errors.New("missing Chief failure target")
		}
		if err := model.Unmarshal(args[0], &target); err != nil {
			return nil, err
		}
		current, err := c.current()
		if err != nil {
			return nil, err
		}
		request, err := readFailure(current, target)
		if err != nil {
			return nil, err
		}
		return nil, c.submit(model.WithChiefResend(ctx), request, nil, &target)
	case "moku:submit":
		if len(args) != 1 {
			return nil, errors.New("moku:submit expects one request")
		}
		var request SubmitRequest
		if err := model.Unmarshal(args[0], &request); err != nil {
			return nil, err
		}
		return nil, c.Submit(ctx, request)
	case "moku:clear":
		if len(args) != 0 {
			return nil, errors.New("moku:clear takes no arguments")
		}
		return nil, c.Clear(ctx)
	case "moku:cancel":
		if len(args) != 1 {
			return nil, errors.New("moku:cancel expects the observed cancellation identity")
		}
		var request model.CancellationRequest
		if err := model.Unmarshal(args[0], &request); err != nil {
			return nil, err
		}
		return c.CancelTarget(ctx, request)
	case "moku:stage-attachments":
		if len(args) != 1 || c.config.StageAttachments == nil {
			return nil, errors.New("Chief attachment staging unavailable")
		}
		return c.config.StageAttachments(ctx, args[0])
	default:
		return nil, model.NewError("UNKNOWN_COMMAND", "Unknown Chief command")
	}
}
func (c *Coordinator) current() (model.ThreadRecord, error) {
	c.mu.Lock()
	id := c.id
	c.mu.Unlock()
	if id != "" {
		return c.config.Thread(id)
	}
	records, err := c.config.Threads()
	if err != nil {
		return model.ThreadRecord{}, err
	}
	for _, record := range records {
		if record.Moku {
			return record, nil
		}
	}
	return model.ThreadRecord{}, errors.New("Chief session is not initialized")
}
func (c *Coordinator) Submit(ctx context.Context, request SubmitRequest) error {
	return c.submit(ctx, request, nil, nil)
}

func (c *Coordinator) submit(ctx context.Context, request SubmitRequest, voice *voiceBinding, resend *failureTarget) (returned error) {
	ctx = diagnostics.EnsureTrace(ctx)
	diagnostics.Event(ctx, "moku.submit", "admitting")
	defer func() { diagnostics.End(ctx, "moku.submit", returned) }()
	ctx, finish, err := c.begin(ctx)
	if err != nil {
		return err
	}
	defer finish()
	inputRaw, encodeErr := json.Marshal(request.Input)
	if encodeErr != nil {
		return encodeErr
	}
	validated, parseErr := model.ParsePublicAgentInput(inputRaw)
	if parseErr != nil {
		return parseErr
	}
	request.Input = validated
	publicRequest := request
	if c.config.ClaimThreadInput != nil {
		record, readErr := c.current()
		if readErr != nil {
			return readErr
		}
		var release context.CancelFunc
		ctx, release, err = c.config.ClaimThreadInput(ctx, record.ID)
		if err != nil {
			return err
		}
		defer release()
	}
	admissionCtx, cancel := context.WithCancel(ctx)
	admission := &userAdmission{cancel: cancel}
	c.mu.Lock()
	c.admissions[admission] = true
	c.mu.Unlock()
	defer func() { cancel(); c.mu.Lock(); delete(c.admissions, admission); c.mu.Unlock() }()

	if c.config.CanonicalizeInput != nil {
		request.Input, err = c.config.CanonicalizeInput(admissionCtx, request.Input)
		if err != nil {
			return err
		}
	}
	if err := c.queue.Lock(admissionCtx); err != nil {
		return err
	}
	defer c.queue.Unlock()
	if resend != nil {
		current, readErr := c.current()
		if readErr != nil {
			return readErr
		}
		if _, err = readFailure(current, *resend); err != nil {
			return err
		}
	}
	return c.admitSettings(admissionCtx, func(admissionCtx context.Context) error {
		return retryConfigurationAdmission(func() error {
			if err = admissionCtx.Err(); err != nil {
				return err
			}
			record, err := c.ensure(admissionCtx)
			if err != nil {
				var host hostUnavailable
				if resend == nil && voice == nil && record.Moku && admissionCtx.Err() == nil && errors.As(err, &host) {
					return c.recordHostFailure(admissionCtx, record, publicRequest, request.Input, host.code)
				}
				return err
			}

			entries, err := c.sendContext(admissionCtx, request.Input, request.DirectoryTag, request.DirectoryScopeID)
			if err != nil {
				diagnostics.Event(admissionCtx, "moku.submit", "context_failed")
				return err
			}
			entries, err = c.withSuperThreadContext(admissionCtx, entries, request.SuperThreadID)
			if err != nil {
				return err
			}

			if err := c.startVoiceInput(voice, record.ID); err != nil {
				return err
			}

			c.mu.Lock()
			injection := c.injection
			c.mu.Unlock()
			if resend != nil {
				if err := c.setResendState(admissionCtx, *resend, "ready", "unconfirmed"); err != nil {
					return err
				}
			}
			result, err := c.config.SendSession(admissionCtx, record.ID, request.Input, injection, entries, func(result SendResult) error {
				current, readErr := c.current()
				if readErr != nil {
					return readErr
				}
				if current.ID != record.ID {
					return errors.New("Chief admission owner replaced")
				}

				rowID := model.FollowUpRowID(admissionCtx)
				if rowID == "" {
					rowID = newID()
				}
				row := userMessage(request.Input, rowID, time.Now().UnixMilli())
				row["executionId"], row["resendRequest"] = result.ExecutionID, publicRequest
				if voice != nil {
					if result.ExecutionID == "" {
						return errors.New("Chief did not confirm an execution for the voice handoff")
					}
					row["voiceSessionId"], row["voiceHandoffId"], row["executionId"] = voice.call.id, voice.handoff, result.ExecutionID
				}
				if err := c.appendTranscript(context.WithoutCancel(admissionCtx), record.ID, row); err != nil {
					return err
				}
				if voice != nil {
					c.mu.Lock()
					voice.execution = result.ExecutionID
					c.mu.Unlock()
				}
				return nil
			})
			if err == nil {
				c.rememberDispatch(result.ExecutionID, entries)
				if resend != nil {
					return c.setResendState(context.WithoutCancel(admissionCtx), *resend, "unconfirmed", "sent")
				}
			} else if _, rejected := err.(*plugin.MokuAdmissionRejectedError); resend != nil && (rejected || err == plugin.ErrMokuConfigurationPending) {
				if releaseErr := c.setResendState(context.WithoutCancel(admissionCtx), *resend, "unconfirmed", "ready"); releaseErr != nil {
					return errors.Join(err, releaseErr)
				}
			}
			return err
		})
	})
}

// CancelTarget applies the user's observed cancellation identity to the current
// Chief session. A stale presentation cannot interrupt a replacement.
func (c *Coordinator) CancelTarget(ctx context.Context, request model.CancellationRequest) (model.CancellationResult, error) {
	ctx, finish, err := c.begin(ctx)
	if err != nil {
		return model.CancellationResult{}, err
	}
	defer finish()
	record, err := c.current()
	if err != nil {
		return model.CancellationResult{}, err
	}
	if record.ID != request.ThreadID {
		return model.CancellationResult{Status: model.CancellationStale}, nil
	}
	if c.config.InterruptThreadTarget == nil {
		return model.CancellationResult{}, errors.New("Chief fenced interruption capability unavailable")
	}
	return c.config.InterruptThreadTarget(ctx, request.ThreadID, request.ExpectedCancellationID)
}

func (c *Coordinator) Clear(ctx context.Context) error {
	ctx, finish, err := c.begin(ctx)
	if err != nil {
		return err
	}
	defer finish()
	c.mu.Lock()
	pending := len(c.admissions) > 0
	c.mu.Unlock()
	if pending {
		return errors.New("Chief 正在运行，停止后才能清空 session")
	}
	if err := c.queue.Lock(ctx); err != nil {
		return err
	}
	defer c.queue.Unlock()
	return c.admitSettings(ctx, func(ctx context.Context) error {
		record, err := c.current()
		if err != nil {
			return err
		}
		c.mu.Lock()
		pending = len(c.admissions) > 0
		c.mu.Unlock()
		if pending || live(record) {
			return errors.New("Chief 正在运行，停止后才能清空 session")
		}
		settings, revision, err := c.config.Settings()
		if err == nil && c.config.PrepareSettings != nil {
			settings, revision, err = c.config.PrepareSettings(ctx)
		}
		if err != nil {
			return err
		}
		configuration, err := c.resolveHost(ctx, settings, revision, record.HarnessID)
		if err != nil {
			return err
		}

		replacement, err := c.config.ReplaceSession(ctx, record.ID, configuration)
		if err != nil {
			return err
		}
		c.installConfiguration(replacement, configuration)
		return nil
	})
}
func (c *Coordinator) Respond(ctx context.Context, response model.RespondRequest) error {
	ctx, finish, err := c.begin(ctx)
	if err != nil {
		return err
	}
	defer finish()
	if err := c.queue.Lock(ctx); err != nil {
		return err
	}
	defer c.queue.Unlock()
	return c.admitSettings(ctx, func(ctx context.Context) error {
		current, err := c.current()
		if err != nil {
			return err
		}
		exe := current.Observation.LatestExecution
		if response.OwnerThreadID != "" && response.OwnerThreadID != current.ID || exe == nil || exe.Status != "waiting-for-user" || response.ExecutionID != "" && response.ExecutionID != exe.ExecutionID {
			return model.NewError("INTERACTION_STALE", "This Chief interaction is no longer pending")
		}
		response.ExecutionID = exe.ExecutionID
		record, err := c.ensurePrepared(ctx, false)
		if err != nil {
			return err
		}
		if record.ID != current.ID {
			return model.NewError("INTERACTION_STALE", "This Chief interaction is no longer pending")
		}
		if c.config.RespondThread == nil {
			return errors.New("Chief interaction response unavailable")
		}
		return c.config.RespondThread(ctx, record.ID, response)
	})
}
func (c *Coordinator) admitSettings(ctx context.Context, operation func(context.Context) error) error {
	if c.config.WithSettingsAdmission != nil {
		return c.config.WithSettingsAdmission(ctx, operation)
	}
	return operation(ctx)
}
func (c *Coordinator) ensure(ctx context.Context) (record model.ThreadRecord, err error) {
	err = c.admitSettings(ctx, func(ctx context.Context) error { record, err = c.ensurePrepared(ctx, true); return err })
	return
}
func (c *Coordinator) ensurePrepared(ctx context.Context, prepareIdle bool) (model.ThreadRecord, error) {
	if err := ctx.Err(); err != nil {
		return model.ThreadRecord{}, err
	}
	settings, revision, err := c.config.Settings()
	if err != nil {
		return model.ThreadRecord{}, err
	}
	current, currentErr := c.current()
	if !prepareIdle && (currentErr != nil || !live(current)) {
		return current, currentErr
	}
	if (currentErr != nil || !live(current)) && c.config.PrepareSettings != nil {
		settings, revision, err = c.config.PrepareSettings(ctx)
		if err != nil {
			return current, err
		}
	}
	c.mu.Lock()
	applied := c.applied
	c.mu.Unlock()
	if currentErr != nil {
		configuration, err := c.resolveHost(ctx, settings, revision, "")
		if err != nil {
			return model.ThreadRecord{}, err
		}
		current, err = c.config.EnsureSession(ctx, configuration)
		if err != nil {
			return current, err
		}
		c.installConfiguration(current, configuration)
		applied = &configuration
	} else if applied == nil {
		configuration := SessionConfiguration{HarnessID: current.HarnessID, Settings: current.Settings, AppliedSettings: settings, SettingsRevision: revision, Cwd: c.config.Workspace}
		if c.config.ReadSessionConfiguration != nil {
			stored, storedErr := c.config.ReadSessionConfiguration()
			if storedErr != nil {
				return current, storedErr
			}
			configuration = stored
		}
		c.installConfiguration(current, configuration)
		applied = &configuration
	}
	identityChanged := false
	preference := settings.Moku.HostHarnessPreference
	if !live(current) && applied != nil && !applied.Unapplied && (preference == "" || preference == "auto" || preference == current.HarnessID) {
		identity, err := plugin.NativeRoleIdentity(ctx, c.config.Harnesses[current.HarnessID], current.Cwd, current.Settings)
		if err != nil {
			return current, err
		}
		identityChanged = identity != applied.NativeIdentity
	}
	if !live(current) && applied != nil && (applied.Unapplied || identityChanged || !sameMokuSettings(applied.AppliedSettings, settings)) {
		profileChanged := applied.Unapplied || !reflect.DeepEqual(applied.AppliedSettings.Moku.ExecutionHarnesses[current.HarnessID], settings.Moku.ExecutionHarnesses[current.HarnessID])
		resolveHost := applied.Unapplied || identityChanged || profileChanged || settings.Moku.HostHarnessPreference == "auto" || settings.Moku.HostHarnessPreference != applied.AppliedSettings.Moku.HostHarnessPreference
		configuration := SessionConfiguration{NativeIdentity: applied.NativeIdentity, HarnessID: current.HarnessID, Settings: current.Settings, AppliedSettings: settings, SettingsRevision: revision, Cwd: current.Cwd}
		if resolveHost {
			resolved, resolveErr := c.resolveHost(ctx, settings, revision, current.HarnessID)
			if resolveErr != nil {
				return current, resolveErr
			}
			configuration = resolved
			if configuration.HarnessID == current.HarnessID && configuration.NativeIdentity == applied.NativeIdentity && !profileChanged {
				configuration.Settings = current.Settings
			}
		}
		if configuration.HarnessID != current.HarnessID || configuration.NativeIdentity != applied.NativeIdentity && (!applied.Unapplied || !current.IsEmptyChiefShell()) {
			// A queued terminal notification must not lose its reply when this owner is archived.
			if err := c.restoreFailure(ctx, current); err != nil {
				return current, err
			}
			configuration.PreserveHistory = true
			current, err = c.config.ReplaceSession(ctx, current.ID, configuration)
			if err != nil {
				return current, err
			}
		} else {
			if c.config.ConfigureSession == nil {
				return current, errors.New("Chief configuration persistence unavailable")
			}
			for {
				err = c.config.ConfigureSession(ctx, current.ID, current.Revision, configuration)
				if err == nil {
					break
				}
				var conflict *model.Error
				if !errors.As(err, &conflict) || conflict.Code != "REVISION_CONFLICT" {
					return current, err
				}
				latest, readErr := c.config.Thread(current.ID)
				if readErr != nil || !latest.Moku || latest.ID != current.ID || latest.Revision == current.Revision {
					return current, err
				}
				current = latest
				if live(current) {
					return current, errors.New("Chief configuration changed while native work became active; retry after that work settles")
				}
				if configuration.NativeIdentity != applied.NativeIdentity && (!applied.Unapplied || !current.IsEmptyChiefShell()) {
					return c.ensurePrepared(ctx, prepareIdle)
				}
				if profileChanged {
					resolved, resolveErr := c.resolveHost(ctx, settings, revision, current.HarnessID)
					if resolveErr != nil {
						return current, resolveErr
					}
					configuration = resolved
				} else {
					configuration.Settings = current.Settings
				}
			}

			if err = c.config.CloseSession(ctx, current.ID); err != nil {
				c.mu.Lock()
				c.cleanupFailure = err
				c.mu.Unlock()
				return current, err
			}
			current, err = c.config.Thread(current.ID)
			if err != nil {
				return current, err
			}
		}
		c.installConfiguration(current, configuration)
		applied = &configuration
	}
	c.mu.Lock()
	injection := c.injection
	c.mu.Unlock()
	if injection == nil {
		description, describeErr := c.describeTargets(ctx, applied.AppliedSettings)
		if describeErr != nil {
			return current, describeErr
		}
		entries, collectErr := c.collectContext(ctx, "session-start", applied.AppliedSettings)
		if collectErr != nil {
			return current, collectErr
		}
		// Target options and worktree rules are already in the tool schemas.
		// Routing preferences are captured from the applied settings.
		instructions := []string{DefaultSystemPrompt()}
		if guidance := ModelRoutingGuidance(applied.AppliedSettings.Moku); guidance != "" {
			instructions = append(instructions, "Model routing guidance:\n"+guidance)
		}
		tools := c.tools(current.ID, description)
		ownerID, capturedSettings := current.ID, applied.AppliedSettings
		injection = &plugin.Injection{AdmitNewExecution: func(ctx context.Context) error {
			return c.validateTargetAdmission(ctx, ownerID, capturedSettings)
		}, Instructions: instructions, ContextEntries: entries, Tools: &plugin.ToolInjection{Mode: "exclusive", Bindings: tools}}
		if err = c.config.OpenSession(ctx, current.ID, injection); err != nil {
			if prepareIdle && live(current) && errors.Is(err, plugin.ErrRoleNativeOwnerChanged) {
				latest, readErr := c.current()
				if readErr == nil && latest.ID == current.ID && !live(latest) {
					return c.ensurePrepared(ctx, true)
				}
			}
			return current, hostUnavailable{err, "startup"}
		}

		if err = ctx.Err(); err != nil {
			cleanupErr := c.config.CloseSession(context.WithoutCancel(ctx), current.ID)
			return current, errors.Join(err, cleanupErr)
		}
		c.mu.Lock()
		c.injection = injection
		c.mu.Unlock()
	}
	return c.config.Thread(current.ID)
}
func (c *Coordinator) installConfiguration(record model.ThreadRecord, configuration SessionConfiguration) {
	c.mu.Lock()
	for _, scope := range c.scopes {
		scope.cancel()
	}
	c.scopes = make(map[string]executionScope)
	if c.id != record.ID {
		c.scopeRevision = record.Revision
	} else {
		c.scopeRevision = max(c.scopeRevision, record.Revision)
	}
	if c.voice != nil && c.voice.owner != "" {
		c.voice.cancel(errors.New("the coordinating Chief configuration changed; start a new voice call"))
	}
	c.id = record.ID
	c.applied = &configuration
	c.injection = nil
	c.generation++
	c.runContext = nil
	c.runContextGeneration = c.generation
	wake := c.refreshWake
	c.mu.Unlock()
	if wake != nil {
		select {
		case wake <- struct{}{}:
		default:
		}
	}
}
func (c *Coordinator) resolveHost(ctx context.Context, settings model.Settings, revision int64, current string) (SessionConfiguration, error) {
	preference := settings.Moku.HostHarnessPreference
	candidates := []string{}
	if preference != "" && preference != "auto" {
		candidates = append(candidates, preference)
	} else {
		if current != "" {
			candidates = append(candidates, current)
		}
		ids := c.harnessOrder()
		for _, id := range ids {
			if id != current {
				candidates = append(candidates, id)
			}
		}
	}
	failures := []error{}
	for _, id := range candidates {
		h := c.config.Harnesses[id]
		if c.config.HarnessEnabled != nil && !c.config.HarnessEnabled(id) {
			failures = append(failures, fmt.Errorf("%s is disabled", id))
			continue
		}
		if h == nil || !h.Descriptor().SupportsRole(plugin.ChiefHostRole) {
			failures = append(failures, fmt.Errorf("%s cannot host Chief", id))
			continue
		}
		merged := mergedSettings(settings, id, true)
		if available, err := c.available(ctx, h, merged); err != nil || !available.Available {
			if available.RequiresExplicitSelection && id == current {
				return SessionConfiguration{}, hostUnavailable{fmt.Errorf("当前 Chief Host 配置不可用（%s: %s）。请在设置中选择兼容的 Host 或模型。", id, available.Reason), "host"}
			}
			if err == nil {
				err = errors.New(available.Reason)
			}
			failures = append(failures, fmt.Errorf("%s: %w", id, err))
			continue
		}
		defaults, err := h.Settings().DefaultThread(merged)
		if err != nil {
			failures = append(failures, err)
			continue
		}
		var previous *model.SessionRecord
		var previousIdentity string
		if id == current {
			if record, readErr := c.current(); readErr == nil && record.HarnessID == id {
				previous = &record.SessionRecord
				c.mu.Lock()
				if c.applied != nil {
					previousIdentity = c.applied.NativeIdentity
				}
				c.mu.Unlock()
			}
		}
		resolved, identity, err := plugin.ResolveRoleSettings(ctx, h, c.config.Workspace, defaults, previous, previousIdentity)
		if err != nil {
			failures = append(failures, err)
			continue
		}
		return SessionConfiguration{NativeIdentity: identity, HarnessID: id, Settings: resolved, AppliedSettings: settings, SettingsRevision: revision, Cwd: c.config.Workspace}, nil
	}
	return SessionConfiguration{}, hostUnavailable{errors.Join(append([]error{errors.New("Chief 没有可用的 Host Harness")}, failures...)...), "host"}
}
func (c *Coordinator) available(ctx context.Context, h plugin.Harness, settings json.RawMessage) (plugin.Availability, error) {
	if probe, ok := h.(plugin.AvailabilityProbe); ok {
		return probe.Probe(ctx, plugin.SettingsRequest{Settings: settings, Cwd: c.config.Workspace}, "exclusive")
	}
	installation, err := h.Detect(ctx, c.config.Workspace)
	return plugin.Availability{Available: installation.Status == "available" || installation.Status == "installed", Reason: installation.Message}, err
}
func mergedSettings(settings model.Settings, id string, execution bool) json.RawMessage {
	if execution {
		if value, exists := settings.Moku.ExecutionHarnesses[id]; exists {
			return model.CloneRaw(value)
		}
	}
	if value, exists := settings.Harnesses[id]; exists {
		return model.CloneRaw(value)
	}
	return json.RawMessage(`{}`)
}

func live(record model.ThreadRecord) bool {
	return record.Observation.BackgroundWork != nil || (record.Observation.LatestExecution != nil && !record.Observation.LatestExecution.Terminal())
}
func valueOrEmpty(value *string) string {
	if value == nil {
		return ""
	}
	return *value
}
func newID() string {
	var value [16]byte
	if _, err := rand.Read(value[:]); err != nil {
		panic(err)
	}
	return hex.EncodeToString(value[:])
}
func textInput(value string) model.AgentInput {
	return model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: strings.TrimSpace(value)}}}
}

func sameMokuSettings(a, b model.Settings) bool {
	return reflect.DeepEqual(a.Harnesses, b.Harnesses) && reflect.DeepEqual(a.Moku, b.Moku)
}

func (c *Coordinator) harnessOrder() []string {
	ids := []string{}
	seen := map[string]bool{}
	for _, id := range []string{"pi", "codex", "claude", "opencode"} {
		if c.config.Harnesses[id] != nil {
			ids = append(ids, id)
			seen[id] = true
		}
	}
	extra := []string{}
	for id := range c.config.Harnesses {
		if !seen[id] {
			extra = append(extra, id)
		}
	}
	sort.Strings(extra)
	return append(ids, extra...)
}
