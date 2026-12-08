# Codex Harness

Thread manifests carry a bounded TOC `answer` selected from that execution's
last nonempty assistant timeline item whose status is neither streaming nor
failed, matching the Agent reader. Selection precedes clipping and applies to
running, waiting and terminal executions; no eligible reply means an empty
excerpt. Full state retains its aggregate `answer`, and Overview keeps its own
card/reasoning policy. No fallback crosses execution or fork-history boundaries.

Exact execution forks accept `{executionId}` through the existing Forker. The
adapter resolves the native user-message client identity, requests `lastTurnId`
on `thread/fork`, verifies the returned history boundary and trims public fork
history to that execution. Missing/unsupported checkpoints fail closed; the
source must satisfy the existing idle/native-work gates. See
[Report continuation](../../../../design/reading.md).

[adapter.go](adapter.go) constructs the adapter; [executable.go](executable.go) discovers the user's installed Codex. [native.go](native.go) and [transport.go](transport.go) own app-server sessions, JSON-RPC and process cleanup. Codex owns model/account configuration and native history; Chief owns admission, durable public state and injected application capabilities.

Installation owns the shell pipeline's process group and both output readers. Cancellation and leader exit drain descendants with bounded TERM/KILL cleanup
before returning; uncertain cleanup remains an error. Combined captured output
is limited to 8 MiB, and cancellation, output-limit and nonzero-exit failures
remain observable.

Codex publishes model choices, supported reasoning controls and service tiers.
Ordinary task creation accepts explicit selectors and passes them to the native
session. The live session checks the requested permission policy.

[Role session identity](role_identity.go) reads the selected native provider
configuration, resolves its named credential and headers from the launch
environment, and binds the Codex home and SQLite location. ChatGPT login
supplies the user and workspace across access-token refreshes.

The [global voice relay](voice/README.md) uses its own native app-server and account admission. Its media lifetime is independent of ordinary Codex task handles.

## Settings, tools and execution

A staged execution reports **Connecting to Codex**. The first native turn ID
confirmed by `turn/start` or `turn/started` advances that execution to
**Running**. A more specific status already received, such as a request for
input or connection recovery, retains precedence.

[settings.go](settings.go) requires explicit model, thinking and service-tier choices for ordinary task creation. `default` is the standard tier; other tiers use native identifiers. During initial import, CLI 0.171.0 can return `service_tier = "fast"` in `config/read`. An exact tier ID takes precedence. Otherwise Chief pins `priority` for that setting only when the selected model advertises it. Display names do not establish support. Pinned profiles and explicit task settings use catalog IDs. A missing/null/boolean tier in a task request is not inheritance. Native replies confirm the effective tier; explicit null means known standard, while absence is unreported. [presentation.go](presentation.go) uses reported execution facts for Fast status before falling back to requested settings.

The [native Settings editor](../../../../app/macos/Sources/Plugins/Harnesses/Codex/CodexSettings.swift) reads a saved reasoning effort from either `effort` or an explicit `thinking` choice. It displays `thinking.mode = off` as `none`. An effort edit writes one choice and preserves the other profile fields.

[tools.go](tools.go) exposes injected tools through an authenticated local MCP bridge with a schema budget sized for the supplied definitions. Tool execution is bound to the admitted native thread/turn and cancellation context. Exclusive injection disables unrelated native/MCP tools. Stock resource-helper names do not confer authority: the bridge returns no resources/templates and has no resource-read implementation.

Every injected tool's original input schema is also serialized into one
`developerInstructions` contract block on native start, resume and fork. Codex's
tool-parameter conversion can drop conditionals and obscure selector-only
unions; the instruction copy preserves the full declarative contract, including
references, exact numbers and nested native choices. This applies automatically
to new tools, without tool-name checks, schema simplification or producer flags.
MCP definitions and callback validation remain unchanged. The block is built
from the current preparation's bindings and does not accumulate on caller
instructions. Empty injections add nothing; output schemas are not duplicated.
Full input schemas add context proportional to their serialized size. Schema
descriptions and literals are explicitly framed as data, not new instructions.

The bridge preserves JSON number precision in arguments, request identities and
structured results. Retired turns cannot borrow a successor's admission window.
Terminal settlement cancels and drains the turn's injected tool callbacks before
publishing completion; bridge Close seals admission and joins HTTP handlers after
cancellation. Native JSONL writes observe request cancellation even when the
process stops reading; an incomplete write retires that uncertain channel.
Native pipe deadlines preserve fully written frames when cancellation races with
the write returning, so a response-wait cancellation does not kill the session.
Prepared launch resources are disposed even when cancellation prevents process
startup, so isolated configuration does not outlive a rejected launch.

Each managed workspace-write turn carries its current sandbox policy, including configured paths and any additional paths granted by Chief. An empty additional grant uses the native policy for the next turn even when the app-server session is reused. [Workspace admission](../../../services/workspaces/README.md#continuing-a-task)

Thread Read uses a separate ephemeral native fork when source history is
available. The fork uses the source history home with exclusive tool configuration, no injected tools, read-only sandboxing and approvals disabled. It does not request a managed worktree write grant. Missing history or a failed fork read uses a snapshot fallback in an
isolated read-only session and temporary workspace. A read that completes without text or supplies no nonblank answer text for 30 seconds after turn acknowledgement or the last answer text fails that attempt. Reasoning and tool traffic do not extend the interval. A failed fork can retry once against the saved snapshot. If only a snapshot is available, one fresh snapshot attempt can retry a silent or empty answer. The snapshot prompt includes the trailing 192 KiB of the serialized source state, so long histories can omit earlier details. Both attempts share the Runtime read deadline and retire their native owners before returning or retrying. Moku records one tool operation.

The fork reply must identify a different native thread before Chief sends the question. Each temporary session is registered with the Handle and releases its own registration on return. A failure retiring a native process or its isolated configuration stops the lookup before another attempt. The caller also receives errors removing the snapshot workspace. Handle Close cancels and joins in-flight reads before returning. Read answers
are not projected into the source session; their native processes, temporary
workspace and one-shot configuration homes are drained on successful cleanup. Ownership release, process exit, temporary-file cleanup and source-state
preservation are implemented responsibilities of that read owner.

Public thread creation and public forks identify the native thread source as `user`. Private sessions, temporary history reads and prompt completions use native defaults. Resume requests `excludeTurns` and obtains the existing thread ID without loading a transcript into the setup reply. The [large history replay](../../../../tools/e2e/codex-resume/run.py) resumes 18 saved turns with 1 MiB replies through the production adapter. A turn start observed on the resumed thread before Chief reserves an execution retires the owner. A cancelled or timed-out thread setup retires the process before it can accept another request. The setup RPC has a 30-second limit.

Resume supplies tool definitions again while preserving native history in the same home. Tool schema changes do not themselves discard compacted context. Ordinary/extend modes share a home; exclusive mode uses isolated configuration. User-global Codex configuration is not rewritten.

Exclusive app-servers disable the native plugin feature at process launch. Native
startup can synchronize the curated marketplace before thread configuration is
applied. A new isolated thread home therefore needs no curated plugin checkout.
Reopening an existing home preserves native history and any retained checkout.
[Native startup replay](../../../../tools/e2e/README.md#codex-isolated-plugin-cache)

Exclusive sessions do not copy `auth.json` or own refresh tokens.
[isolated_auth.go](isolated_auth.go) reads the source native account through
`getAuthStatus` in a fresh source app-server, preserving native file/keychain
selection. ChatGPT access credentials use `chatgptAuthTokens`; API keys use native
API-key login. The isolated server forces ephemeral credential storage. Reopening
a retained home removes any obsolete credential snapshot without removing history.
Native forced-login/workspace settings and the ChatGPT backend URL remain part
of the isolated configuration.

On `account/chatgptAuthTokens/refresh`, source reads and refreshes serialize per
canonical native home within this Runtime. A new source process observes external
rotation or login changes; an already replaced token is reused without another
refresh. Only a still-current rejected token triggers native refresh. Missing,
malformed, unchanged rejected tokens and account or user changes fail; the adapter
never replays user input. Native Codex owns coordination with other native clients;
this Runtime gate does not lock other apps or Runtime processes. Auth callbacks
have a nine-second deadline, run separately from session notifications, and are
cancelled and joined when their isolated owner closes. Credentials remain in
memory and are never projected or logged.

Isolated configuration preserves native `features.respect_system_proxy` and
`features.system_proxy_fallback` boolean settings, including explicit false.
Missing settings retain Codex defaults. Other native feature flags are not
copied into the isolated home; exclusive tool restrictions remain authoritative.

[interactions.go](interactions.go) owns approvals and forms. Command approval details include the supplied command or parsed actions, working directory, and managed-network protocol and host. The reason is shown as the title. File-change approvals display any requested write root and the retained paths from the matching file-change item in the same turn. When Codex supplies no matching path data, only the available request details appear. The [offline approval replay](../../../../tools/e2e/thread-transcript/codex-approvals.jsonl) checks the public interaction after the native frames reach the reducer.

The app-server client advertises both `openai/form` and `openai/standard-form-input`. Standard MCP form requests in public threads use the same interaction and response path. Automatic Computer Use grants require recognized server/app metadata, an empty confirmation schema and offered session scope. Grants are limited to the live native session and app, clear on policy/process retirement, and do not create an always-allow rule. Unrelated input and native script review retain their own rules.

Native nonblocking questions remain visible without pausing the execution.
Assistant and reasoning text remove NUL before entering durable projections,
whose text contract forbids NUL, so one native text fragment cannot prevent final
settlement. Streaming assistant text is retained only in the bounded projection,
without an unused unbounded native copy.

After the first turn confirmation, Chief waits up to 60 seconds for execution progress, or five minutes at high or xhigh reasoning effort. Reasoning, assistant text, a tool starting or an actionable request disarms that deadline, including progress received before confirmation. Input echoes and heartbeats do not qualify.

[connection_recovery.go](connection_recovery.go) begins recovery only for retryable native errors. Five consecutive retries or 60 seconds without execution progress retires the owner. Real assistant/reasoning/tool/actionable progress resets the window; heartbeats or accepted follow-ups do not. Healthy long tasks have no inherited recovery deadline. Already dispatched input is never automatically replayed.

Prompt Completion and Thread Read prefer messages tagged `final_answer` or `final`. For unphased output they use assistant text following the last tool activity. Explicit commentary and questions stay out of the result. A turn that supplies only explicit commentary or pre-tool narration yields a missing-answer error. An unphased message with no subsequent tool activity remains eligible for compatibility with older responses. The conversation retains each message. On an interrupted or failed turn, a terminal snapshot can update an unfinished message’s text while its timeline status records cancellation or failure. An individual item completion retains its completed status. The [turn output property](turn_output_property_test.go) varies the phases, individual item completions and snapshot suffix over the same native trace for both consumers.

An EOF on native stdout releases pending RPCs even when the process stays alive. Queued notifications precede the exit callback. A broken input pipe briefly waits for the process exit status and captured stderr so startup errors include available native diagnostics.

Terminal publication completes before another input reuses a reservation. When `turn/steer` returns exactly `-32600 / no active turn to steer`, RPC rejection can arrive before queued terminal notifications. The adapter waits on that captured turn's completion within the request deadline, then checks durable settlement before Core reserves a successor. It does not reissue steering to poll for completion. An undispatched ended reservation may be replaced through Core admission once; a rejected dispatched steer remains a failed audited attempt without changing the original execution's outcome. [background.go](background.go) reconciles turn-scoped activities and native background terminals. Interrupt waits for authoritative cleanup; failed/unknown terminal listing cannot be treated as empty.

A positively unadmitted follow-up removes only its captured message ID and its
user-message timeline references from the old execution, in the same commit as
the audit error. Equal text in other messages is unaffected. This also applies
when an exact native rejection is known but waiting for settlement times out;
that timeout still does not authorize a successor. Generic transport failures
retain their input because native acceptance is unknown. Core can reserve a
successor only after the existing durable-settlement gate and successful commit.
No delivery status is added to the native text/time message UI. See the
[input identity contract](../../../../design/composer.md).

During an active turn, `serverRequest/resolved` closes the pending interaction
whose native RPC ID matches in the addressed thread. Numeric and string IDs
are distinct. Other pending approvals and MCP forms keep their places in the
execution. A duplicate withdrawal has no further effect.

Text and reasoning deltas commit in 50 ms batches, flushing earlier at 1,024
events or 256 KiB. The first native reasoning status publishes immediately; repeated
identical analysis statuses do not flush each chunk. Nonempty command output
deltas and MCP tool progress reset native recovery. They neither advance the
Thread revision nor flush pending deltas. The command completion supplies the
bounded output from its native `aggregatedOutput` field. Reader boundaries,
including completion and cancellation, flush pending deltas before settlement.
The native adapter retains reasoning prefixes for completion reconciliation;
assistant text comes from streamed deltas and authoritative completed items
without a second unused accumulated copy.

Reasoning prefixes are tracked per native item, source (summary/content) and
part index. A part's first nonempty delta carries its paragraph boundary;
subsequent chunks append without separators. Timeline, execution aggregate and
live foreground insert a blank line at boundaries, preserving existing newlines.
Completed items reconcile each part independently and repeated completions add
nothing. The same retained text feeds Overview and restored/execution history;
boundaries already lost in older retained text cannot be reconstructed.

File-change activities retain their unique native paths through completion and
renderer projection. The native execution summary counts distinct paths across
activities, so one patch touching several files reports its actual file scope.
A source without path facts uses a neutral changed-files label.

The shared reader consumes the ordered timeline with its referenced entities.
An error notice and the turn's summary marker can describe one failure.
The reader shows that diagnostic once and retains separate notice identities,
including notices with equal text. Terminal replay of a previously published
native failure retains the first occurrence. [Thread Markdown](../README.md#thread-markdown)

## Initial response cards

The overview renderer supplies `initialResponseScope`, computed from the full
execution index and fork/history provenance before compaction. This fixed-size
fact is projection-only and never enters canonical session state. Native cards
use it for ordinary threads with zero or one execution; eligible agent content
retains its existing precedence. Other scopes omit the field.

Settings directory, execution-default capture and auto-review capability reads
share one bounded catalog acquisition. Configuration, model list, Computer Use
and version facts are read concurrently from the same native process; default
capture uses that same server. Auto-review reuses that configuration,
and a settings decision validates its model and reviewer from that observation.
A later operation that needs native facts checks its source and cache freshness.
Live admission checks the owning execution session. The launch's
already observed version is reused. Standalone version probes drain their subprocess and reuse successful results
for the same executable and environment fingerprint while the entry is retained.

Codex can report an explicit null `approvals_reviewer` on a new native profile.
This leaves the reviewer unset. Chief checks the native CLI version and the
allowed approval reviewers before capturing its `approve-for-me` default or
starting a session with that selection. A missing reviewer field, an unknown
reviewer, a failed requirements read or a restriction excluding `auto_review`
keeps that mode unavailable. The isolated TOML excludes null settings.

Catalog keys include cwd, executable selection, native environment and selected
config/auth file metadata. Routing additionally observes ancestor `config.toml`
files and explicit file references, not the native home's desktop state, caches
or worktrees. The shared login keychain file is not a Codex account identity;
unobservable keychain/remote account changes still rely on TTL, refresh and live
native authentication. A probe validates files against its captured executable
and environment; a concurrent login-shell refresh cannot invalidate that launch
merely by changing a session variable. Later acquisitions capture the new launch
environment and cannot reuse the old key.

A source change during discovery rejects publication. After the native process
drains, one fresh acquisition can recover credential initialization or a settled
configuration edit. Persistent changes fail after two attempts. Cancellation,
native read errors and cleanup failures do not authorize a replacement. No task
input is dispatched or replayed by catalog recovery.
Per-key refresh, independent cancellation, success-only five-minute reuse and
shutdown joining use [discovery](../../../platform/discovery/README.md). A failed
partial observation can describe its own failure but earns no successful TTL.
No credential snapshot is written to disk.

For settings and execution defaults, a newer write to `models_cache.json` for the
selected Codex client version expires a completed observation early. This lets
the next catalog acquisition recover from a bundled fallback after the native
cache is refreshed. If the compatible cache's model array changes during a strict read,
Chief discards that result and obtains a fresh native enumeration. A second
change rejects the observation. A rewrite of identical model bytes leaves the
in-flight observation valid and still expires it for the next independent read.
Strict readers also verify their captured source before consuming a cached
result or a probe supplied by another reader.
A write from a different client version leaves the cached
observation's ordinary lifetime in effect. The file supplies only a freshness
hint. A fresh app-server still enumerates under its captured configuration and
account, and the returned list alone supplies model choices and capabilities.

The [catalog freshness property](catalog_property_test.go) generates client versions
and private cache writes before, during, or after the first successful read.
A readable timestamp and matching client version on a newer write must trigger
one new enumeration. A strict read after that reuses the result. A different
client version, malformed timestamp or older write preserves the first result.
Virtual time distinguishes probe start from publication. The property exercises
the native stamp reader and shared discovery cache with a counted probe. Real
account enumeration and Settings refresh interactions require separate evidence.

The [model cache content property](native_catalog_content_property_test.go)
checks compatible private files whose timestamps, outer metadata, model IDs and
advertised capabilities change. The comparison covers the encoded model array.
The [strict reader property](strict_catalog_readers_property_test.go) exercises
cold acquisitions, cache hits and in-flight results against a local native peer.
It checks settled and repeatedly changing sources plus the origin of cached models.

The [settings observation property](settings_observation_property_test.go)
exercises Thread resolution, permission edits, initial capture and pinned
validation with a shared in-flight catalog read. With a stable source it counts source reads
and which operations require the model, configuration or reviewer facts when
those facts fail or forbid the reviewer.

No settings-performance replay for this Harness is configured in this source tree.

Turn-scoped reader projections omit plan steps, explanations and timeline markers
before encoding and copying them to native clients. Canonical, overview, context
and full/execution projections retain those facts. Empty required plan arrays
preserve native decoding, and surviving timeline identities/order remain intact. Deferred turn projections retain failed activity labels and details so errors
remain readable without loading or showing ordinary execution work. Failed tools
retain bounded completion diagnostics as well as command output. Foreground
and background command completions render NUL as `␀` before clipping the output
for display and persistence. Diagnostics take priority over large partial
results within the retained bound. Completion
classification uses explicit native failure/cancellation, command exit codes and
tool-result `isError`; output text is never a status heuristic. A completion-only
frame carries enough activity identity to survive recovery without a start frame,
and a repeated start cannot erase a completed diagnostic. Existing stored
diagnostics already discarded by earlier versions cannot be reconstructed by the
reader; no history rewrite is performed.

Hook starts and completions retain their activity identity. Reported status
messages and output entries supply bounded detail. Failed or blocked Hooks
retain a failure diagnostic, and stopped Hooks retain their cancellation.
An otherwise empty Agent reader shows the execution's own status while an
output-free Hook runs. Reported Hook output, tool calls, failures and
cancellations qualify for the work summary.

Lightweight deferred execution projections record meaningful activity `detail` by
native activity ID before stripping its body. The native Agent reader uses that
presence to distinguish completed no-output Hook bookkeeping from actual output;
canonical activity state and full execution content remain unchanged.

Matching id/status/name-only Hook JSON in saved running or successful activity
records counts as lifecycle metadata. Unknown fields retain their detail.

Lazy Moku delivery uses `SendRequest.FollowUpOnly`. The adapter checks its own
active execution before retaining input and returns `ErrFollowUpUnavailable`
when the target is gone; it must not create a replacement execution for this
request. Ordinary sends retain their existing admission behavior.

`search.go` supplies completed-execution public passages with their execution IDs
for Moku grep. Existing index text joins the same passages, preserving its prior
exclusions. This extracts only retained Chief state, not complete native history;
see the [search contract](../../../services/threadsearch/README.md#moku-deterministic-grep).

Execution reasoning summaries persist `reasoningTokensByGeneration` on newly
admitted turns. Final `rawResponse/completed` usage replaces the count for its
stable response ID; duplicate observations cannot add another call. Missing or
invalid reasoning counts remain null, suppressing the summary total. The map is
retained in full, compact, historical and fork projections. `usage` retains its
native last-call meaning for existing consumers; neither its snapshots nor the
session-wide token total is summed. Turns admitted without the map have no
certified execution total and do not acquire a misleading suffix-only total
when resumed. Unfinished calls contribute only after reporting usage.
Asynchronous telemetry receives an owned event snapshot before the notification
receiver adds projection metadata, so ledger reads cannot race those writes.

Compact renderer directories retain up to 600 characters of `answer` for each
execution, including historical executions, so Report can display a bounded
assistant excerpt without acquiring full conversation content. Native
`executionPreview` pairs that exact execution's text with its own timestamps.
Prompt, reasoning and tool-payload admission is unchanged; no latest-execution
fallback is used for historical references.

The [configuration module](../../../services/dispatchconfig/README.md) publishes
this adapter's ordinary settings options. The provider can use native discovery
caches internally. A missing inventory does not prevent Chief from starting.

The native reader includes hidden models, follows every `model/list` cursor, and
rejects malformed pages, duplicate identities and cursor cycles instead of
reporting a truncated directory as complete.

App-server spawn fixes the originator to the same `chief_desktop` client used
by initialize, including pre-initialize model discovery. Full pagination still
cannot attest whether native discovery silently fell back to bundled metadata;
see [evidence limits](../../../services/moku/catalog-evidence.md).

Native enumeration evidence is described in the [catalog guide](../../../services/moku/catalog-evidence.md).

ChatGPT cold/background probes have a best-effort three-second window to observe
native cache refresh and enumerate again. Timeout, cache-stamp read failure or a
failed second enumeration retains the first complete result. A matching warm
snapshot returns immediately and failed refreshes preserve it with a failure
note. First-page/later-page errors and empty initial inventories still reject a
cold acquisition. No static candidate or failed page prefix is synthesized.
See the [catalog admission contract](../../../services/moku/catalog-evidence.md).

## Property boundary: PBT-CODEX-TERMINAL

`state.go` admits a new execution only when no retained turn is active;
`ReduceEvent`, `AppendFollowUp` and `SettleExecution` edit only active turns.
`RejectFollowUp` can append an audit notice to a terminal turn, but does not change
its public execution result. `DecodeState` validates the durable state and
`ResolveExecution` projects the canonical execution facts.

[PBT-CODEX-TERMINAL](../../../../tools/verification/pbt/codex/terminal_property_test.go)
generates start/event/follow-up/rejection/settle action sequences with up to 100
retained executions, Unicode text from `a`, `中`, `🙂`, newline (0–32 runes),
text-delta/text-final/status/done/error events and all three terminal outcomes.
Command completions include two to five generated text fragments separated by
NUL and exit codes 0 or 1. Each activity must retain its identity, the status
for that exit code and the fragments separated by visible `␀` characters.
After every step the durable state must decode; once terminal, the public execution
must remain deeply equal through later actions. Each rejected follow-up adds
exactly one notice. The oracle reads production state/projections, not a second
reducer. This covers reducer ordering and terminal retention, not native RPC,
authentication, tools, all event kinds or process cleanup. Run `make pbt-go`;
seed, budget and replay commands are in the [PBT guide](../../../../tools/verification/pbt/README.md).
