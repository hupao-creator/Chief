# Chief coordination

Chief is the assistant’s display and prompt identity. The implementation uses
`moku` for its module, tool namespace, persisted role fields and command names.

[coordinator.go](coordinator.go) owns Moku's conversation, admission queue, saved/applied execution configuration and native handle. [ports.go](ports.go) declares injected Runtime capabilities. Ordinary tasks remain Runtime-owned; Moku coordinates them through admitted tools and lifecycle facts.

Startup restores the owner of surviving work. An idle conversation keeps its
saved owner until the next eligible input. Recovery runs outside the settings
admission gate. Runtime verifies the captured source and settings revision
before applying a configuration. User input retains the admission gate through
its admission callback. Historical input has a separate native delivery receipt.
The coordinator's serial queue observes cancellation while waiting, so abandoned
inputs release their claims before a slow owner finishes.
Cancellation of a waiter does not interrupt the admitted owner.

**PBT-MOKU-QUEUE** exercises the production admission queue with 1–8 generated
cohorts of 1–12 waiters and cancellation subsets. A held owner provides a barrier:
cancelled waiters must return before that owner releases, surviving waiters must
enter exclusively, and the same queue must remain usable for subsequent cohorts.
The [property](admission_property_test.go) does not assume FIFO scheduling or set
a user-experience latency budget; its 3s deadline is a deadlock guard.

If an execution ends while preparing its follow-up, Runtime checks saved versus
applied settings before admitting a successor. The coordinator prepares fresh
settings, instructions and context once when Core confirms that no input was
consumed. This covers typed, lifecycle-event and durable outbox inputs. An exact
native `ErrExecutionEnded` can provide that guarantee; wrapped or uncertain
native failures cannot authorize replay or clear an uncertain outbox attempt.

## Changing the coordinating Harness

An ordinary Agent can keep running while Chief accepts typed or spoken input
on the same native account, provider and session storage. Refreshing the login
shell rechecks the native binding. A changed binding takes the same exclusive
admission gate as a coordinating Harness switch. While it is busy, the input
is rejected before it is admitted to either owner.

The first effective input for a replacement owner can carry recent admitted
user messages, successful Talk replies, and settled `create_thread` and
`send_to_thread` facts. The Runtime reads the host transcript of the retained
Chief owners in conversation order. A complete user row without an execution
ID or a saved resend payload is the admitted user record in older Alpha
profiles. A host startup failure carries its saved resend payload and no
execution ID. Its input stays with the failed owner. Dispatch outcomes keep the target and
execution identities where known. An interrupted legacy operation can have an
unknown outcome. These records describe prior work and authorize no new action.

The conversation reader, original attachment ownership, tool receipts and
pending interactions keep their existing owner identities. The new owner starts
with an empty native session on a cross-Harness switch, including a switch
back. It receives attachment names from earlier messages. The current request
uses its own retained files, directory hints, report-source lookup and exclusive
tools. Clearing Chief history also removes previous owners from the handoff.
[Wire contract](../../core/plugin/README.md#role-history-on-a-native-input) ·
[Runtime property](../../../tools/verification/pbt/runtime/role_handoff_property_test.go)

## Tools and creation

[tool_schema.go](tool_schema.go) composes tool schemas from Harness declarations. `create_thread` accepts either a `target` object with exactly one Harness key containing its native settings, or a saved `roleId` when task roles are configured. Each Harness has its own named property, so model-facing fields and catalog descriptions retain their ownership even when a host discards root composition keywords. Inclusive property hints expose model/thinking choices only within that Harness; native fields are never merged across targets. The target's union selects a key without validating other Harnesses' options, keeping bounded error output focused on the supplied target. [schema_validation.go](schema_validation.go) and each Harness validate the actual request before execution; the parser decodes the one key into the existing internal Harness/options pair. Before validation, [schema_validation.go](schema_validation.go) repairs one narrow serialization fault: a container that a Harness stringified where the schema declares object/array is decoded, while declared strings, invalid JSON and values hidden behind `$ref`/`$defs` or conditional keywords pass through unchanged so the original schema error still surfaces.

Fixed tool schemas compile once per installed binding and are reused for that
configuration generation. Published option changes are delivered through context and preserve the installed bindings.
The target schema and context list the selected Harnesses that declare the ordinary Agent Thread role.

For an ordinary Antigravity Thread, `target.agy.model` carries the exact published native ID. The destination handles authentication, permission requests and terminal observation. Further user inputs can resume the same native session. [Antigravity dispatch](../../plugins/harness/agy/README.md)

The Codex Harness additionally places the original injected input schemas in
native developer instructions, so its model can read the complete creation
contract even when native tool-schema conversion drops composition details.
Moku retains the same named-target schema and authoritative validation; Pi,
OpenCode and Claude continue receiving their existing definitions.

[tools.go](tools.go) implements `grep_threads`, `list_threads`, `create_thread`, `remove_worktree`, `get_thread_status`, `send_to_thread`, `interrupt_thread`, `ask_thread` and `talk`. Tool calls and results are audited under the owning Moku execution; cancellation follows the captured owner. Creation success means the target input was admitted, not that its work has completed. Listing and queries retain bounded, explicit public access. `ask_thread` makes a model request against an ordinary Agent Thread history fork or captured snapshot; it does not return raw history, send a message to the source, or change source state. The snapshot can be stale and is not a live status query. Terminal events arrive automatically; do not poll for progress or readiness.

When at least one enabled Harness implements `AccountUsageReader`, Chief also receives `read_account_usage`. Its `harnessId` choices come from the enabled readers independently of task dispatch targets. A request such as `{"harnessId":"agy"}` reads the current account through that Harness in the Chief workspace. The owning tool execution retains the response. Each new query starts a fresh read. [Antigravity quota](../../plugins/harness/agy/README.md#account-usage)

The `tags` filter on `list_threads` uses the same [name key](../taglabel/README.md) as Overview. A task whose directory label or semantic tags match appears once, including when several stored spellings match.

Each page reads ordinary Thread summaries at one committed revision. The list
filters archived tasks and computes the total across all matches before paging
by update time and Thread ID. A later page can observe a newer revision.

If a history question exceeds the [Runtime read deadline](../../core/runtime/README.md#coordination-state-lifetime), Chief receives a failed tool result and can continue its turn. The tool transcript records the failure against the execution that asked the question.

Tool scopes follow the current Moku Thread's monotonic record revision, not the
arrival order of commit callbacks. A delayed metadata notification cannot
cancel a successor's tools or revive a completed execution's scope. Reinstalling
configuration for the same Thread preserves that revision floor; replacement
and restart initialize it from the adopted Thread. Older terminal facts still
settle their own audit rows independently of scope authority.

Tool-operation transcripts are business records, committed under the owning
Chief execution. Each entry retains the native `harnessCallId` when supplied,
the host call and invocation IDs, the arguments and the completion result.
A callback rejected before admission returns its error through the bridge.

**PBT-MOKU-SCOPE** generates valid execution histories with running, waiting and
terminal observations, then delivers their commit callbacks in arbitrary order
with duplicates. Only the highest observed owner revision may control tools;
superseded contexts are cancelled and stale callbacks cannot revive them.
Same-owner configuration installation preserves the revision floor, while a new
owner establishes its own floor. [The property](scope_property_test.go) calls the
production coordinator transitions, using 1–12 executions and bounded callback
permutations. It checks cancellation authority, not provider I/O, transcript
contents, physical UI interaction or timing. Run `make pbt-go`; seed/evidence
controls are in the [PBT guide](../../../tools/verification/pbt/README.md).


Moku guidance defaults to managed `worktree:true` for tasks in a committed Git workspace, even without parallel tasks. It reserves `false` for tasks without an eligible Git workspace, explicit requests for the existing checkout, or tasks requiring its uncommitted changes or live state. The caller selects the boolean explicitly. With `worktree:true`, Chief creates the worktree before starting the Agent. The tool instructs Moku to tell the Agent in its task prompt that it is already in the managed worktree.

The tool passes an explicit absolute `cwd` through unchanged, including whitespace in a path component. Filesystem validation and the Harness use the selected directory.

Every `create_thread` call supplies `worktree` as a boolean. `false` uses an explicit existing directory or allocates a temporary workspace. `true` requires an explicit committed Git workspace. The result distinguishes base `workspace.cwd` from execution `workspace.worktreeCwd`. A nonblank `worktreeName` requires `worktree:true`. This optional directory label stays separate from the task title; [workspace rules](../workspaces/README.md) define validation, normalization, collisions and reported adjustments.

On an explicit cleanup request, `remove_worktree` accepts only the owning ordinary
`threadId`. Its binding uses the current Chief execution scope and records the
call and result in the tool transcript. Success returns `ok`, `threadId` and
the confirmed `absentRoot`. A partial removal reports the retained path or pending write. Retry with the same owning `threadId`. The thread still reports its base `workspace.cwd`
and directory tag. Its former execution directory is available as
`workspace.removedWorktreeCwd`. See the [removal checks](../workspaces/README.md#explicit-removal).

Ordinary task creation uses the destination adapter's static argument contract.
The model, provider, thinking controls and service tiers visible to Chief come
from [published dispatch configuration](../dispatchconfig/README.md). A model
directory can be absent, partial or unavailable when a task begins. The
coordinator reads the selected providers' latest publication on natural input.
A new publication can steer a running execution whose host supports atomic
follow-up-only delivery. Other hosts receive the latest state on the next input.
Idle publication cannot open a session or start work. Failed native dispatch
preserves a known created Thread ID so Chief can inspect it before trying again.

Every new execution crosses Runtime's common `admitMokuExecution` boundary:
initial Send, renewal after exact unconsumed `ErrExecutionEnded`, and native
Accept. Typed and relay submissions share Send. The immutable injection captures
the applied settings and installs its authority callback before native
Open. The callback is not serialized to tools or instructions. Native new work
during Open is refused until preparation is published, avoiding reentrant lock
acquisition. Background work cannot exempt new foreground executions from saved
configuration checks. Steering an already admitted execution keeps
its original configuration.

The coordinator's idle checks are preparation optimizations, not authority.
Runtime holds configuration and final admission ownership while deciding whether
to reserve a new execution. It calls the guard before allocating a new execution
ID, native Send or native project/commit. A changed preparation returns the exact
configuration-pending sentinel for one safe reprepare. Other Core rejection
reasons retain an exact `MokuAdmissionRejectedError`; durable notifications can
release their unconsumed attempt without treating wrapped/uncertain native errors
as replay permission. With pending configuration and live background work, input
remains blocked until the old work drains instead of reopening underneath it.

**PBT-DISPATCH-ADMISSION** drives the injected creation tool with OpenCode
discovery offline. A generated native peer accepts or rejects an unpublished
model. The property checks the exact selector, one send, one durable Thread,
and its ID in the acknowledgement or rejection.

**PBT-DISPATCH-LIFECYCLE** generates publication, natural input, capability,
execution identity and status changes. It checks inactive and waiting sessions,
coalescing, previous delivery and native rejection at the coordinator port.
The runtime also pins the expected execution and enforces follow-up-only
delivery at native admission.

Both creation/follow-up prompt schemas carry target-routing guidance. Explicit
user choices take precedence over general routing preferences within the allowed
models. A new task can use a saved `roleId` or native options under the single
Harness key in `create_thread.target`. Moku addresses the receiving Agent
with the actual work and omits only dispatch requirements already fulfilled by
that selection. A target-model choice alone is not a request for a child Agent.
Explicit child-Agent, parallel-work and role requirements, and model names or
quoted instructions meaningful to the task remain part of the assignment.
`send_to_thread` retains the existing target configuration; an unsatisfied routing
choice needs a suitable target or a user-visible explanation, not an instruction
to spawn a replacement child.

This is coordinator guidance across Harnesses, not a semantic runtime guarantee.
The runtime validates native target options and forwards the supplied task text
without model-name or delegation-keyword filtering. It cannot mechanically
distinguish routing intent from task content, and the target's own instructions
or judgment can still cause subdelegation. Existing dispatched tasks and native
histories are not rewritten; updated guidance is injected on session preparation.

### Native tool delivery and target receipts

[Tool admission](tool_receipts.go) reserves one transcript row per identified
native delivery under its Chief Thread and execution. Concurrent copies join
the in-flight call. A later copy reads the durable result, including its error
classification. Reusing a key with conflicting arguments fails before dispatch.
A new invocation, including an explicit whole-request resend in a new Chief
execution, can run identical arguments. Adapters without a delivery key get
an independent host operation.

A valid `create_thread` or `send_to_thread` call reserves its ordered target
slots before dispatch. Each slot has a receipt ID. For creation, the child
ID is saved in the transaction that publishes the shell. Immediately before
native Send the slot holds the reserved execution ID and `uncertain`. The
`thread.input-accepted` transaction changes it to `accepted`. Unattempted
slots keep `not-called`. A known rejection before handoff records `rejected`.
A process exit or Chief cancellation settles the tool from those facts.
The recovery path performs no native send. Read the child and execution
identified by the receipt to determine how the task itself progressed.

The conversation projects target receipts in first-occurrence order. A child
remains locatable by its Thread ID even if its first input has no acknowledgement.
A later port error preserves the execution already recorded at acceptance.
A recovered batch retains each target's outcome. When an Alpha operation
has only a saved tool response, an explicit success naming the target and
execution supplies its receipt. A target with no such evidence stays
unconfirmed. Reading a completed Alpha operation preserves its stored response.

**PBT-MOKU-TOOL-DELIVERY** generates concurrent copies, conflicting arguments
and independent calls with the same prompt. It compares the injected binding's
results, receipt IDs, conversation projection and target's persisted native
inputs across two Chief executions. [Property](../../../tools/verification/pbt/runtime/tool_delivery_property_test.go)

**PBT-MOKU-TOOL-INTERRUPTION** exits a child Runtime process at a generated
target of a three-target batch, before native Send, after the peer writes its
input, or after the Runtime accepts it. It reopens the same SQLite profile
and compares each public receipt with the receiving Thread's native history.
[Property](../../../tools/verification/pbt/runtime/tool_interruption_property_test.go)

**PBT-MOKU-SAVED-RECEIPTS** opens a profile containing an unfinished batch,
a created child and a completed Alpha batch twice. Generated target order,
execution IDs and first-input states must preserve the ordered receipts,
the child link and the original Alpha response on both reads.
[Property](../../../tools/verification/pbt/runtime/tool_saved_receipts_property_test.go)

### Follow-ups to ordinary Threads

`send_to_thread` accepts `{"target":["id1","id2"],"prompt":"..."}` or
`{"threadId":"id1","prompt":"..."}`. Supply exactly one target field. The
array takes 1–100 IDs, including repeated entries. The tool validates the
whole request before admitting input, then sends the same trimmed prompt once
per distinct ID in first-occurrence order. Each send uses the normal Thread
Handle, existing Harness and model settings, and Runtime lifecycle. An idle
Thread can start a new execution, a running Thread can receive a follow-up,
and a Thread waiting for an interaction can reject it. The current Chief
Thread and retained Chief history are ineligible.

A batch returns `{ok, results}`. Each result has `threadId` and `ok`.
Successful results include `executionId`, `startedNewExecution` and `hint`
for automatic terminal notifications. Unsuccessful results include `error`.
The batch `ok` is true only if every distinct target acknowledged input.
A failed target leaves other results intact. Cancellation stops further
admission attempts and preserves acknowledgements already received. The
single-target form returns the acknowledgement directly and reports a send
failure as a tool error. The complete ordered batch result is retained in the
Chief tool transcript. Open sessions receive these tool definitions on
configuration preparation.

**PBT-MOKU-SEND** invokes the tool binding captured at native session open
against Runtime and SQLite. Generated target permutations, repeated IDs and
invalid payloads check ordered acknowledgements, deduplication, validation
before side effects, ordinary-Thread eligibility and the legacy response.
Durable input events verify which Threads received the prompt. See the
[property inventory](../../../tools/verification/pbt/README.md) for the domain
and evidence controls.

## System prompt and injection boundary

[DefaultSystemPrompt](prompt.go) names the assistant Chief and covers
coordination, invisible assistant replies and the distinction between information
for Moku itself and information needed by delegated Agent Threads. It describes
when a Talk message expires and how to
direct the user to a Thread for a detailed answer.
[Coordinator preparation](coordinator.go) injects that string as its only built-in
`Injection.Instructions` entry, independently of the number of target Harnesses.
`DescribeThreadCreation` supplies tool schemas, not an additional instruction
block or prose target roster. Tool schemas and context remain separate instruction/data boundaries.

The provider also receives configuration, context and tool definitions.

- In omitted/custom mode, saved `Moku.RoutingGuidance` is appended verbatim as
  user configuration after the built-in prompt and has no sentence cap within its existing settings
  limits; it neither replaces the base nor overrides explicit
  user routing choices.
- Existing tool descriptions and schemas retain their full contracts: explicit
  native argument shapes, routing, worktree naming, Talk
  limits, execution links and bounded Thread queries.
- `ContextEntries` contain session-start workspace context and before-send directory, telemetry, evaluation and notification context, including runtime
  interpretation/safety guidance and variable user or native text; they have
  their own size limits and no sentence cap.
- Runtime passes the injection through `OpenMokuThread` to the native Harness:
  Codex `composeInstructions`, Claude `systemPrompt`, Pi `bridgeConfig` and
  OpenCode `Configure` compose it with context and, where needed, historical
  seeds or restoration guidance. Depending on the adapter, subsequent context
  travels in messages or native system configuration.
- Native engines/providers may supply their own system instructions, workspace
  instructions or session history alongside the coordinator instructions.

Talk limits, execution links, native options and worktree naming live in
their tool contracts. Native session preparation injects current guidance; stored native
history retains its original messages.

## Talk

The coordinator prompt calls for a Talk reply to a direct request, a handoff acknowledgement before ending a dispatch turn, and a result or blocker when the requested work settles or needs help. Chief keeps internal coordination private and handles background events quietly when there is no new outcome or action for the user. A native Harness question or approval can request input through the Dock interaction panel. Chief avoids repeating that request or an update already delivered by Talk.

Detailed work belongs in the ordinary Agent Thread. To point the user to a specific run, include `[short label](chief://execution?threadId=THREAD_ID&executionId=EXECUTION_ID)` in Talk. Use the exact pair from the tool result or lifecycle event and percent-encode query values when needed. A message can link to several runs.

`talk(text)` accepts up to **320 Unicode code points** including all URLs, labels, whitespace and newlines, and at most **two explicit line breaks**. LF, CR, vertical tab, form feed, NEL, LINE SEPARATOR and PARAGRAPH SEPARATOR each count as one break. CRLF counts as one break and two code points. Automatic wrapping depends on the display width and does not use this break budget.

The injected schema sets `maxLength` and shares its [description](prompt.go) with the tool. The coordinator rejects blank text, NUL and extra line breaks. A failed call adds neither a replacement notification nor a Chief conversation reply. A successful call preserves the original text and links. The [compact bar](../../../app/macos/Sources/Host/MokuScene/README.md#talk-and-dispatch) opens the newest successful message at the top for 60 seconds, and the [Chief Bar conversation](../../core/runtime/README.md#chief-conversation) retains it.


## Global voice

One [voice relay](../../plugins/harness/codex/voice/README.md) can deliver input to the selected Chief. The owner is pinned at call startup. A handoff follows the same serialized input, configuration and execution admission as a typed submission. The destination admission callback persists the original utterance with `voiceSessionId`, `voiceHandoffId` (the completed native user segment ID) and the actual `executionId`, including when the Harness steers an existing execution.

Talk follows the ordinary tool audit and the successful reply appears as text in the Chief conversation. The media relay receives a terminal Harness failure only for the current voice binding. An admitted typed input, a newer native voice segment, a replaced Chief configuration or the end of the call revokes the previous handoff’s authority to end the call. An accepted tool operation and execution keep their ordinary audit and lifetime.

## Context

Moku collects registered [Context contributions](../../hosts/contexthost/README.md) at their declared hooks. Harness-native model/account facts retain their owners.

Periodic telemetry collection warms message-scoped account sources. Moku
collects their current readings at each outgoing message, including when
the other Harness readings are already cached. An unreadable account source
leaves its capacity unknown. OpenCode contributes one message-scoped entry with
separate availability for its Go subscription and its `zen` prepaid balance.
[OpenCode account binding](../../plugins/harness/opencode/README.md#permission-and-account-boundaries)

Outgoing workspace context reads ordinary Thread summaries when a selected
directory needs resolving. It includes up to eight distinct working directories
from that scope, most recently updated first. Explicit directory mentions
supply the hint directly.

### Usage ledger

Each Harness has its own account ledger. Native window readings supply the
provider's percentages, units and reset information. Local generation and cost
samples add per-model totals to windows with matching attribution. A monetary
window accepts only positive costs.

The sample's `observedAt` selects the newest retained cycle whose first reading
is at or before that time. The cycle also respects its known closing time,
inclusive. A later first reading takes precedence at that instant. A timestamp
outside the retained intervals contributes no totals. Samples queued before
any window was discovered may contribute to its first reading.

The ledger retains the current cycle and up to three completed cycles per
window, subject to file compaction. An empty completed cycle stays available
for late samples and appears in the public history once it has model totals.
A change of metering or attribution starts a fresh window history. Schema 2
persists the readings, model totals, pending samples and up to 4,096 recent
sample IDs across normal close and reopen. Redelivery of a retained ID leaves
the totals unchanged. Historical aggregates carry no per-event timestamps for
reconstructing an earlier allocation.

## Durable system notifications

Ordinary Thread terminal transitions write a Moku outbox entry in the same SQLite
transaction as the observation. The coordinator drains it at startup and once per
second, retrying failures before native Send (including unavailable configuration
and pending user interaction). Admission removes the entry durably; metadata
updates do not create duplicate deliveries. Thread deletion and history reset
remove their pending facts. Native admission is not proof of task completion.
Production Moku subscribes only to live Chief-role commits. The durable outbox
delivers ordinary terminal transitions without a second copy of their native
history. Configurations without an outbox use the general committed-thread
subscription for live notifications. Already queued Moku terminal audit
settlement stays local and drains during shutdown.

For an acknowledged user Stop, the terminal notification includes the same
lifecycle `event.source` field as a direct input, with value `user`.
The `thread.interrupt-acknowledged` event identifies the child in
`event.subject.id` and the interrupted execution in `event.data.executionId`.
The terminal observation retains its native status. Without an acknowledged
user Stop, the terminal notification omits this event. A live-only coordinator
receives the same acknowledgement as a separate execution-specific notice.

Direct user input to an ordinary Thread writes a **lazy** system notification in
that input's successful admission transaction. Idle Moku keeps it queued without
starting an execution. The next ordinary Moku input (typed input or a
wake-producing terminal fact) carries pending lazy notifications as separate
system context, preserving the original user input and its transcript. The shared
notification formatter preserves the direct-to-thread warning: the child has
already received this input; Moku must neither resend it nor treat it as a new
request addressed to itself.

While an execution is active, the outbox poll can deliver lazy notifications as
internal follow-ups on Harnesses advertising safe `FollowUpOnly` steering. Codex
supports this. Claude, Pi and OpenCode keep them queued for the next independent
input because their native protocols cannot prove atomic active-only admission. Core rechecks active admission and never reserves a successor
for a lazy-only send, even if native Send reports that the execution just ended.
Such a confirmed unconsumed notification returns to the queue. Waiting-for-user,
configuration and preparation failures also retain pending work. Lazy delivery is
not a wake source; ordinary terminal notifications retain their existing wake
behavior. Production uses the durable outbox rather than the live user-input
subscription, so restart and subscriber timing cannot lose accepted facts.

A transaction-owned sequence orders multiple notifications. Each send captures a
batch; its attempt transaction fences all selected identities, and its admission
receipt removes exactly that batch. Stale polling snapshots cannot resend an
already bundled notification. Inputs committed after the snapshot remain queued
for an active follow-up or the next independently triggered execution. Thread
deletion and full history reset remove queued notifications; changing Moku's
Harness preserves them for its replacement conversation.

Before entering native Send, Runtime persists an
uncertain attempt for the selected batch. A transport
failure or crash in this interval cannot prove whether the provider consumed the
notification, so these entries are retained and never automatically replayed.
A later run failure does not replay an already admitted
notification. Admission proves retention, not that the model read or acted on it. Use authenticated
`moku:deliveries` with no arguments to inspect pending facts. Restart the runtime
to fence the old native workers, inspect the native conversation, then invoke
`moku:resolve-delivery` with one object containing `id` and `decision`:
`retry-confirmed-unadmitted` only after confirming non-admission, or
`acknowledge-confirmed-admitted` after confirming admission. Decisions are audited;
the current runtime cannot reconcile its own uncertain attempts. Exactly-once
provider effects cannot be guaranteed without provider idempotency support.

Uncertainty is operator-visible through the authenticated Runtime command API. It is not published as Talk, a client error
banner or a recovery button, and these commands are not Moku tools. Invoke
`moku:deliveries` with `args: []` to inspect retained entries. After restarting
the Runtime and checking the native conversation, invoke `moku:resolve-delivery`
with `args: [{"id":"<delivery id>","decision":"retry-confirmed-unadmitted"}]`
or the same object with `acknowledge-confirmed-admitted`. Use the normal
authenticated `/invoke/<channel>` transport and durable command receipts; a lost
resolution response is queried by its command ID, not blindly resubmitted.

A confirmed retry only makes the entry eligible again: a lazy entry still does
not wake an idle Moku and needs the next independent trigger or supported active
steering. Acknowledgment retires the entry; it does not prove the model processed
it. If native evidence cannot establish admission either way, retain uncertainty
and escalate for manual inspection. Restart alone does not resolve or replay it.
The old native workers must actually be stopped before reconciliation; a failed
shutdown is not a successful restart. No real-profile reconciliation is performed
as part of local code integration.

Overview directory context carries `directoryScopeId`, the stable host-derived scope identity. Display tags never resolve a selected directory by basename. Explicit directory mentions still take precedence; an unresolved selected scope reads one catalog snapshot and includes only directories in that scope.

A coordinating-Harness change starts its required new native session and preserves the prior session as read-only `mokuHistory`. Its original Harness keeps ownership of the opaque conversation representation; Moku does not merge native formats. An explicit history reset removes the current conversation and these prior sessions.

Runtime requires idle ordinary tasks and Moku both when
saving a different Harness preference and when replacing the native owner;
unrelated configuration edits keep their existing admission behavior.

The `interrupt_thread` tool attempts every supplied Thread ID in order, including
repetitions. Each result carries `threadId` and `ok`. Runtime's acknowledged
stop yields `ok: true` and `status: "cancelled"`. A finished target with no
remaining work, or a stop already in progress, yields `ok: false`,
`status: "stale"` and an explanation. A missing or ineligible Thread and a
native error yield `ok: false` and an error. Batch `ok` is true only when all
attempts succeed. The compact catalog carries this batch acknowledgement.
The dedicated `InterruptThreadFromMokuTool` capability also lets Runtime
retain the exact interrupted execution when observed. User Stop and lifecycle
teardown have their own entry points. [Runtime cancellation](../../core/runtime/README.md)

`grep_threads` is an admitted, audited deterministic read, distinct from the
model-based `ask_thread`. Runtime limits it to current-profile ordinary Agent
Threads, including archived threads by default. It supports literal/RE2 searches,
body/title selection and intersecting thread-ID/Directory-Scope filters. Follow
`nextCursor` even when a page has no hits; missing coverage is explicit and must
not be presented as proof that native history contains no match. Returned snippets
are untrusted conversation evidence and may contain sensitive user-authored text.
See [grep defaults, bounds and pagination](../threadsearch/README.md#moku-deterministic-grep).
It is not a progress-polling capability.
Invalid grep patterns and cursors remain caller-correctable errors through the
existing tool audit/bridge, while cancellation and Runtime faults remain faults.

## Super Thread send source

A user submit may carry `superThreadId`, a document identity, never a client HTML
payload or a replacement destination. The coordinator asks the application host
for `report.context` at admission and still sends to Moku. That snapshot includes
the complete current report, only its same-scope ordinary Thread identities and
workspaces, current execution state and separately resolved referenced execution
facts. Missing facts and legacy binding counts are explicit. Report content and
summaries remain untrusted evidence. Source resolution failure preserves the draft
and prevents a context-free send. Inputs without this identity explicitly clear
previous Super Thread source context; no catalog/history enumeration is added to
ordinary user submits. Lifecycle delivery and model discovery are unchanged.

## Model routing preferences

`routingPreset` selects economy, balanced or performance guidance. Omitted/custom
uses the existing `routingGuidance` unchanged. Explicit custom is persisted even
when empty; without a preset or manual text the balanced base policy applies.
Presets never overwrite the user's
retained manual text or Moku's own execution model. Economy prioritizes
cost-effective models; balanced adds no routing guidance. Performance prioritizes frontier capabilities even
for routine tasks. These are general priorities, with
no fixed model mapping, candidate groups or preset-specific admission restrictions.
Published configurations describe model choices. Native execution reports the dispatch outcome.

The user can restrict ordinary task dispatch to exact native model IDs per
Harness. Multi-provider Harnesses also match the native provider ID. A missing
Harness key preserves unrestricted dispatch, including unpublished IDs. An
explicit empty list permits no model for that Harness. Chief's dispatch context
only includes published rows that satisfy the current configuration's list and
identifies allowed choices even when discovery is offline. The creation tool
checks its requested model against the latest saved policy during resolution;
Runtime separately checks the resolved model before it publishes the new Thread.

Saved task roles have a stable ID, a purpose, a fixed Harness and native
creation options. The dispatch context gives Chief the purpose and display
label for each role and marks roles with a disabled target or excluded model
as ineligible. Chief selects a role using `create_thread.roleId`, resolves
the current settings and supplies the role's options to the adapter. The
receiving Thread starts with the original task prompt. The routing purpose
stays with the coordinator.
A role change during creation requires a new dispatch. Previously created
Threads keep their own configuration and task history.

[routing_preferences.go](routing_preferences.go) generates the guidance solely from
settings. The coordinator appends nonempty guidance after the base prompt with the
`Model routing guidance:` prefix. Explicit user Harness/model/thinking choices
still take precedence through the creation/follow-up tool contracts.

## E2E preparation

The [desktop interaction runner](../../../tools/e2e/README.md) prepares
`E2E-READ-001` by submitting through public `moku:submit`. A deterministic
loopback Responses peer requests the real injected `create_thread` tool through
the real Codex CLI. A fresh profile and usable native model/default directory
are prerequisites; Report/Tag and other Harnesses are disabled through public
settings. Tool admission alone does not establish completion: preparation waits
for the public terminal execution and checks exact output through a scoped
content subscription. `creation.json`, `initial-content.json` and
`initial-oracle.json` retain these facts. This is setup for UI interaction,
not a Moku property suite or evidence of real provider/model behavior.

## Chief failure replies

A failed Chief execution produces one durable failure row. An unavailable host configuration or a host that cannot open can fail before native admission. The coordinator records that public request and failure together. Cancellation and ordinary Agent Thread failures retain their own paths. The public reason comes from an allowlist, with a generic explanation for unclassified failures.

`moku:resend` takes the current Chief thread ID and failure row ID. The coordinator uses the original structured input and its directory and Super Thread selections, revalidates attachments, and prepares the current host configuration. A failure without a saved public request remains readable. The coordinator serializes user admissions and records a claim before native handoff. An exact pre-consumption rejection releases the claim. An uncertain handoff remains fenced across restarts. A confirmed send keeps the historical error and creates its own user turn.
