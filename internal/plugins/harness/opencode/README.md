# OpenCode Go adapter

Direct ordinary input retains `followUp` when `Send` targets an already active
execution. Its existing `createdAt` is the captured submission time, not an
acceptance or model-processing time. Before native I/O, `steerInputs` durably
associates the submitted message ID with its exact native session, execution,
visible input, timestamp, annotations and optional reading row ID. This private association is excluded
from renderer projections and does not create a message or acknowledge admission.
A successful HTTP prompt reply, matching native inbox event, or user-message
history record consumes the association into one canonical message. Duplicate
evidence retains its identity and original execution even after a successor
changes the session's current execution. Different-session/identity conflicts do
not reassign a retained input. Unconfirmed dispatch associations remain private.
Cleanup retains matching late inbox events and persists matching queued inputs
before deleting native inbox items; identity or persistence failure keeps the
item and reports the error. Full/deferred execution projections retain the fact;
Agent detail uses it for compact text/time rows. Unknown imported/native input
identity and child-session prompts do not become user steer rows. Directory
compaction keeps its existing schema; no historical marker is inferred. See the
[input identity contract](../../../../design/composer.md).

Exact execution forks accept `{executionId}` beside the existing message
selector (mutually exclusive). A completed execution resolves to its last root
message in native transcript order and uses the existing checkpoint/import
path. Newer context-entry state is omitted from historical forks. Missing native
checkpoints fail without sending. See
[Report continuation](../../../../design/reading.md).

`New(plugin.HostContext)` composes the OpenCode Harness, settings, native model catalog,
installation, isolated completion, fork/read and Moku telemetry.
The adapter accepts stable OpenCode 2.x releases beginning with 2.0.25. Protocol routes,
native event shapes and the descending session allocator follow the installed
`@opencode/protocol` and `@opencode/schema` 2.0.25 definitions.

[Role session identity](role_identity.go) uses an observation-only server to
read the effective provider, model route and active connection through the
native plugin. The digest is scoped to the selected database, data directory
and launcher. Other providers' credential revisions can trigger a fresh read.

Installation owns npm's process group, its lifecycle-script descendants and both
output readers. Cancellation and leader exit drain them with bounded TERM/KILL
cleanup before returning; uncertain cleanup remains an error. Combined captured
output is limited to 8 MiB, and cancellation, output-limit and nonzero-exit failures
remain observable.

Go owns process startup/shutdown, authenticated HTTP, reconnecting SSE, durable log
reconciliation, session identity reservation, state projections, execution admission,
steering, permissions/forms, tools, model validation and provider/account policy.
The installed external `opencode serve --stdio` process remains the model/tool engine.
Projected messages keep one visible representation: assistant text and reasoning
exist only in their ordered `parts`, user input uses `text`, and tool input/output
use producer-rendered `argumentsDisplay`/`resultDisplay` strings. Raw tool payloads,
assistant aggregates and tool metadata do not enter the renderer projection; the
native reader trusts the projected display instead of rebuilding or checking a
second JSON copy. Canonical state retains only the raw tool payload, not a second
extracted body. Deferred turn projections retain assistant reply text, including
interim and child-session replies, without acquiring execution-detail content.
Child-session user prompts, reasoning and tool displays stay hidden and contribute
`nonempty` markers (`text` only for the hidden child prompt,
`parts:<type>:<ordinal>` for reasoning, `argumentsDisplay`/`resultDisplay` for
tools) so collapse state survives without leaking private work. Error and failed-message payloads, including child sessions, remain
available for independent diagnostics; retained tool failures do not bypass Agent
summaries. Canonical history and full/execution projections retain their
user-visible content and diagnostics under this one-body schema.
Distinct reasoning ordinals remain separate parts through streaming, completion
and history reconciliation. Go and Swift computed reasoning text join those
parts with blank lines; chunks within one part append without separators.

Canonical persisted state is version 2; the renderer projection is a separate,
transient contract that remains version 1. Version 1 canonical state duplicated
assistant text/reasoning as aggregates and tool text beside structured data, so it
is rejected with an explicit rebuild/clear error rather than silently dropping
thinking-only replies; there is no in-place migration before release. If a projection would exceed the content transport boundary, the adapter sends a
bounded fallback instead of failing the whole surface: raw tool payloads are
removed, producer-rendered tool displays and scalar fields are truncated,
assistant parts stay the sole body (no empty aggregate is injected), deferred
`nonempty` presence is filtered from the original envelope to retained message IDs
and surviving parts, and pathological execution, interaction and message counts
are reduced. Unreferenceable oversized or malformed public IDs are dropped instead
of hashed, so observation targets, tool composite IDs and native interaction
public IDs cannot silently diverge. Public and native interactions use the same
pending-first retention. Each retained interaction keeps its complete response
contract: field keys, required fields, option values/sets, defaults, conditions,
validation constraints, external URLs and permission resources are never clipped
or rewritten. Only presentation labels/descriptions may shrink. If a pending
contract cannot fit within the whole-envelope budget, projection reports an
explicit error instead of publishing an unanswerable form or changing the
execution outcome. Authors are capped at Swift's 4,096-byte field limit;
reasoning foregrounds are capped at Swift's 32,768-code-point head guard. A final
whole-envelope check falls back to a minimal legal projection, preserving
execution outcomes, if a non-interaction field still escapes the budget. The adapter may encode the envelope at most six times:
one initial check, four degraded stages, and one fixed-size minimal fallback. Each projection builds a raw collection index on its first field lookup
and releases the encoded collection bytes after indexing. The thread manifest
uses the decoded message previews. Overview looks up raw presence for the
latest eligible todo, and execution resources use the raw tool fields for
ordered display. The projection carries `contentTruncated` so the native reader can explain the
omission/truncation; the authoritative session state is never rewritten. The transport enforces the 32 MiB response/event boundary. An HTTP prompt receipt admits input; terminal native execution facts settle it. New executions retain their input before dispatch. Follow-up message retention
requires a native prompt receipt or matching native inbox/history evidence;
the command's `Admitted` callback still requires its successful HTTP prompt
receipt. Lost HTTP acknowledgement is not automatically retried or converted
into command success merely because a message was recovered. A rejected steer leaves the
running execution available. Permission and form replies release the state lock
while waiting for native HTTP, and interruption cancels and drains those replies.
A native form cancellation retires the addressed form. An HTTP rejection reaches
the caller as a failed reply even when the cancellation event is delayed.

Each SSE connection has three seconds to receive `server.connected`, including
response headers. A missed handshake enters the stream's reconnect backoff.
The deadline ends on that frame. During reconnect, the event worker buffers live
text and reasoning while Chief reads the durable log and the settled-message
export. It drains received chunks in wire order for each open part. Identified
duplicate chunks have one effect. Distinct chunks may contain identical bytes.
A full-value end or exported part supersedes older buffered deltas. The live
handle retains the receipts from the last durable snapshot separately from the
current stream. A full value can replace its live receipts before its write
settles. If the write fails, the readback restores IDs for complete chunks
whose bytes still match the saved part, so replay can add the missing chunks
once. Receipts match the session, execution, message, part kind and ordinal.
An admission rejection with an unchanged durable snapshot leaves the in-flight
export and receipts intact. The next authoritative full value can restore
bytes the connection missed entirely. [Wire replay](../../../../tools/verification/pbt/README.md#adapter-protocol-regressions)

During reconciliation, each idle owner's
`time.idle` must cover the active execution and have a known terminal outcome.
A missing session outcome can be recovered from the latest exported idle
record at the same timestamp. With insufficient evidence, a live execution
remains pending. Startup marks abandoned idle work interrupted.
A Thread retains a native owner whose Close returned an error and surfaces
that error on later cleanup and replacement attempts.

Idle native forms and terminal-state reconciliation use the same automatic
execution admission; detached state clones preserve initialized ownership maps.
Form replies consume Core-validated native values, including hidden defaults and
conditional omission, rather than decoding numeric input a second time. A local
pre-I/O rejection is explicitly classified for safe claim release and retry.
The native Reader computes public interaction IDs with the same v2 JSON-array
SHA-256 encoding as Go. The shared public-form fallback retains form metadata.

The two embedded `.mjs` files are native OpenCode plugin resources. They have no JS
build step and are loaded only by the external Harness. They register native hooks,
forward calls to the authenticated loopback Go bridge, preserve native tool object
identity and read narrow account facts from native APIs. Instructions, seeded history,
exclusive tool policy, request admission, JSON schema selection and account routing
policy are prepared or checked in Go. The application does not launch a separate
Node service for this adapter.
Runtime startup waits for the native plugin inventory to report `chief.harness`
active before its first RPC. OpenCode activates configured plugins asynchronously
after the location boots, and a call made before registration settles is rejected
as `rpc.unavailable` (HTTP 400). The embedded plugin identifies its own inventory
entry by either the entrypoint file or the configured directory after resolving
symlinks; newer OpenCode releases report the configured directory, which must not
be mistaken for an external plugin in isolated sessions.
Bridge configuration is validated and copied before a revision is published, so
invalid schema data or later caller mutation cannot replace a working revision.
The bridge drops superseded configurations that no helper fetched. Each fetched
snapshot holds a lease while the native plugin, an old tool executor or an
outstanding callback can still use it. A release names its root, revision and
lease. The current configuration stays available. Bridge shutdown releases
the remaining snapshots after admitted callbacks finish.
Tool aliases include names such as `__proto__`. Closing the bridge cancels and
joins admitted tool/model callbacks before removing its files; runtime shutdown
also joins the SSE reader and its callbacks. Version probes drain their process
group, including wrapper descendants that inherit output pipes.

Native execution uses one server with OpenCode's native storage, authentication and
cache. Chief registers only its own root sessions and follows their native
children; unowned session API calls and unscoped session enumeration are rejected.
OAuth refresh stays in the native server. Model services and credentials are
configured by OpenCode. Account telemetry helpers live within this Harness.
Credential material is excluded from durable session/UI state.

OpenCode publishes provider, model, thinking and native variant choices to the
[dispatch configuration module](../../../services/dispatchconfig/README.md).
An editable macOS execution profile with only the base model variant available
records the explicit `default` variant in its draft. The base variant remains
selectable alongside named variants. A model change retains a compatible variant
and requires a choice when several options remain and the prior variant cannot
be used.

Catalog identity treats a missing global OpenCode configuration directory and an
empty one as equivalent. Native startup can create that directory on the first
read. Populated directories, symlink targets, explicit configuration files, and
account revisions still participate in discovery invalidation. A required catalog
read retries SQLite lock contention for up to two seconds, subject to caller
cancellation. Each attempt checks the schema and credential revisions in one
read transaction. Advisory cache and quota lookups do a single nonwaiting
read. Persistent contention reports a busy account database. Other SQLite
failures report their numeric code without exposing credential data.
[Cold discovery replay](../../../../tools/e2e/README.md#opencode-cold-discovery)
covers the first catalog read with the installed CLI.
Expired entries trigger an owned background refresh with a 30-second failure
cooldown. Concurrent refreshes do not block routing through the last complete
snapshot. The native phase has
a 30-second cancellation timer and the whole flight a 55-second budget, with
process cleanup joined. Ordinary Thread settings can show the earlier native projection
with `accountCheckPending`. Completion of the account check can request a new
publication. Ordinary dispatch checks the requested fields and sends the native
provider/model/variant. A reported model or variant substitution is an error.
Exclusive hosts retain their live native admission checks.

Chief always selects the native `build` primary agent. Settings normalization,
execution snapshots, effective model presentation, restored Thread settings,
isolated prompts all use build, including previously saved
`plan` selections and native configurations with a different default agent.
The native build agent must be available; there is no fallback to another agent.
Settings omit the Agent selector and description, and creation schemas expose no
agent choice. Native model/variant overrides on build still apply.
The [permission review](#permission-and-account-boundaries) handles native approval requests. Forms require typed responses. Exclusive sessions reject ambient plugins, MCP and tool
execution. Forks reserve new identities and import frozen history upon admission;
reads use native `/fork` and `/generate` in the source database, retaining native
lineage and cache affinity. The source primary request retains a bounded private
instruction prefix; generate restores it only when history anchors still match,
so native instruction folding does not invalidate a warmed provider prefix.
User/assistant/tool messages remain native fork data. Success and cancellation
clean up the temporary session before closing its independently owned runtime.
Text, file/skill references, PNG/JPEG/WebP/GIF images and PDFs are supported. Audio and
nonautomatic image detail remain explicit errors, matching the previous adapter.

## Permission and account boundaries

`permissionMode` accepts `auto` or `default`. An omitted creation option inherits configured Harness mode, falling back to `auto`. Native deny rules block before Chief receives a request. In `default`, each native ask waits for the user. In `auto`, Chief publishes the pending request, then uses the thread’s OpenCode provider and model in an isolated, tool-free completion. Its input contains the workspace, native request and matching tool input when the request identifies a tool call. Up to two reviews use native servers concurrently across the harness. A complete routine verdict within 15 seconds, including queue time, permits one native `once` reply for that pending request and active execution. Risky or uncertain actions, incomplete or oversized evidence (over 32 KiB), and review errors remain available for manual approval. Manual responses take precedence over an outstanding review. A previously persisted pending request stays manual across reconciliation or restart. Forms follow the normal typed response flow.

Chief reads Go subscription windows from the native `opencode-go` provider in
the configured workspace. The provider must have a recognized package, an
official Go route and a single verifiable binding. The native integration
selects the active connection even when other credentials are stored. OAuth
uses the pinned Console workspace and its reported access meters. A private
API key uses the official Go usage endpoint. Conflicting keys, unsupported
routes and ambiguous organization overrides leave capacity unknown. Required
request failures produce an error reading with empty windows. Execution token
counts cannot supply a missing window.

Chief reads Zen prepaid credits through a separate reading for the native
`opencode` provider. It requires a unique official Zen route and an active
Console OAuth workspace bound to that provider. The adapter verifies the
workspace through `/console/api/orgs/current`, then reads
`/console/api/billing/status` with the same bearer and workspace header. Each
request checks that the lease is still valid before sending the bearer. A
`prepaid` / `pay-as-you-go` reply with an integer-string `balanceMicroCents`
exposes an exact decimal USD amount in `zen.balance.total`. Explicit zero is a
valid reading. Failed authentication, unverified workspaces, other billing modes
and missing or malformed amounts produce `zen.availability: unknown` and a null
balance. With an inference API key, account telemetry can use the Go usage
endpoint. Console billing uses native OAuth, with no browser session or cookie.

The `zen` reading has its own availability and provenance. It can succeed with
no Go provider or when Go status fails. Go meters and its paid overflow setting
remain Go facts. A local Go usage ledger read or write failure marks Go usage
as unavailable and preserves the verified Zen balance. A Console spending
budget cannot supply a Zen balance. Zen-only
telemetry contributes no subscription windows to the usage ledger.

The readings are independent of the default model, build agent and variant.
Model discovery and admission check the model's own route and credentials.
Before each Moku message the adapter resolves the local catalog source,
including the native credential selection and revision. An unreadable
configuration dependency prevents reuse.
A source change drops the cached reading immediately.
The background probe uses the captured launch environment and rechecks its
source before publishing. Only the current source can replace the cache.
Remote changes without a local revision rely on the five-minute refresh.

The native Console callback pins credential identity while describing the route and resolving the OAuth lease. Chief reads account usage for the provider and checks the base model route during catalog discovery. Account switches fail the read. Native OAuth refresh remains native; Go telemetry checks official Console authority, organization and routes, rejects redirects and bounds reads. Unknown capacity remains unknown; credentials never enter public settings or persisted sessions.

Temporary environment removal retries only wrapped `ENOTEMPTY` errors at 20 ms intervals for up to two seconds after process drain. Persistent or different errors remain visible and retain the normal failed-cleanup ownership policy.
Isolated configuration discovery, home-relative file references and permission
paths use the native process environment's `HOME`, with the existing
`OPENCODE_TEST_HOME` override for native permission roots. Isolated completion
reports failed session deletion or runtime/workspace cleanup; a runtime cleanup
failure retains the owned workspace.

Reserved JavaScript property names remain valid tool aliases in the bridge;
no installed-native thread replay is configured here.

The reader places child-session work in the execution timeline at its recorded
message and part positions. A child message can be visited explicitly. The
directory and terminal result select eligible primary-session replies. The
assistant's optional `replyError` carries the protocol diagnostic across SSE,
history reconciliation and reopening. A step error before a later settled reply
with displayable text in the same completed execution and user turn is a
recovered diagnostic: the default reader keeps it in execution work while the
expanded view retains the original row. Only the assistant `replyError` is a
step source; execution-level failures, independent diagnostics, errors after the
last successful reply and running, failed or interrupted executions keep their errors
readable. Child reply errors remain delegated. Recovery requires positive
evidence of the native user turn and message order from the authoritative
native transcript. A bounded projection reports `contentTruncated`. Missing
native turn/order fields, stale or partial transcripts, an early successful
HTTP steer acknowledgement before its SSE ordering, and truncation all keep
diagnostics readable instead of reordering the transcript. Confirmed child rows
are excluded from the parent evidence set and retain independent diagnostics.
Inherited read-only
history keeps its diagnostics because copied messages do not retain a reliable
source execution terminal state. Failed tool results can carry both output
and a native diagnostic. A permission with an empty resource list keeps its native actions in the reading view. [Thread Markdown](../README.md#thread-markdown)

A root `session.execution.failed` for the active execution supplies a private
quota deadline for two HTTP 429 responses. For `provider.free-limit`, a positive
integer `retryAfterMs` gives the delay from the native event’s creation time.
For `provider.quota`, a ChatGPT response body with `error.type` equal to
`usage_limit_reached` and a positive integer `error.resets_at` supplies the
absolute Unix reset time in seconds. Both deadlines must fit in safe-integer
Unix milliseconds. The next execution clears the deadline. Public execution
and renderer data retain their existing fields.

When recovering a root session from an export, only the latest failed idle
record at the matching native idle timestamp can supply the deadline. Other
provider failures and display messages retain the ordinary retry policy.

## Initial response cards

The overview renderer supplies `initialResponseScope`, computed from the full
execution index and fork/history provenance before compaction. This fixed-size
fact is projection-only and never enters canonical session state. Native cards
use it for ordinary threads with zero or one execution; eligible agent content
retains its existing precedence. Other scopes omit the field.

The Chief, Tag Agent and Super Thread Agent execution editors, including independent previews, await the complete account-filtered catalog on initial load and Retry. A native read error reaches the editor, and a confirmed account exclusion removes the model and preserves its reason for the selected profile.

Ordinary Thread settings presentation publishes an immutable native model/agent/default catalog
before optional Console account/remote billing checks finish. The response marks
`accountCheckPending`, but the native editor keeps that transient state silent:
the user sees no banner or retry action while account evidence is merely
unsettled, and bounded non-forced rereads fold in the filtered result. Settled
failures still surface through the CLI status message and retry action. A
pending check is not an authentication success. Exact settings validation,
model descriptions and provenance continue to await the complete filtered
catalog. Initial execution-default capture uses native defaults without forcing
a global cache invalidation; execution admission remains native-owned.

The account phase belongs to SettingsAPI after native publication, retains its
existing bounded budgets, and is cancelled/joined on Close. Billing cannot mutate
an already published native projection. Only a verified native Console OAuth
workspace can supply remote billing evidence for model exclusion. Refresh
replaces only the matching cwd/configuration-cwd/executable/environment/file-generation flight; obsolete
results cannot publish. No disk snapshot or credentials enter UI/cache persistence.

Form string defaults use the same Core validator as public answers. In an
OpenCode task conversation, the email field checks for one `@`, a nonempty
local part, a dot inside the domain and no ECMAScript
whitespace. A missing optional answer can be omitted. Clearing a previously
entered address supplies an empty string and requires a valid replacement.
The same format applies to default values. The adapter forwards the accepted
text, including Unicode, under the native field key. Chief Bar checks that
required answers are present and surfaces format errors returned by Runtime.

External URLs use no-base WHATWG parsing, including nonfatal percent-encoding
errors. An empty native form title displays “OpenCode request”. Form and session
identities are required.

This Harness does not advertise `ThreadCapabilities.FollowUpOnly`: its native
input protocol has no proven atomic active-only condition. Lazy Moku notices
therefore wait for the next independently triggered input and travel with its
system context, even while this Harness is running. An explicit follow-up-only
Send returns `ErrFollowUpUnavailable` before retaining or dispatching anything;
ordinary inputs keep their existing behavior.

`search.go` supplies completed-execution public passages with their execution IDs
for Moku grep. Existing index text joins the same passages, preserving its prior
exclusions. This extracts only retained Chief state, not complete native history;
see the [search contract](../../../services/threadsearch/README.md#moku-deterministic-grep).

Accepted inputs retain `ordinary`/`internal` presentation in message state;
native user-message imports also preserve it when supplied in metadata. Both
search projections exclude internal inputs and user messages with unknown
visibility. Grep reports `unknown-input-visibility` for omitted inputs, including
older persisted messages and native messages without a visibility marker. Public
assistant text remains available even when input coverage is incomplete.

Compact renderer directories retain up to 600 characters of execution `summary` for each
execution, including historical executions, so Report can display a bounded
assistant excerpt without acquiring full conversation content. Native
`executionPreview` pairs that exact execution's text with its own timestamps.
Compact card `text` is still a bounded preview, not the full assistant body; when
the card also selects a reasoning part, the preview is retained instead of being
erased, and a selected text part remains the single body. Prompt, reasoning and
tool-payload admission is unchanged; no latest-execution fallback is used for
historical references.

Catalog caches live on the Harness instance and are not persisted to disk. Close
cancels and joins background refreshes; Moku handle replacement retains caches.

The startup RPC crosses OpenCode 2.0.25 plugin activation readiness. The separate
plugin inventory is advisory with a three-second request budget: failure, absence
or unsettled activation is reported in provenance without discarding a working
native model response. Account cache
identity includes native database credential selection/revision columns without
reading secrets or invalidating on unrelated session writes. Neither activation
nor repeated stable model lists attest every remote provider completed discovery;
see [evidence limits](../../../services/moku/catalog-evidence.md).

Native enumeration evidence is described in the [catalog guide](../../../services/moku/catalog-evidence.md).

Production discovery captures its absolute executable and environment through the
same `captureLaunch` helper as ordinary startup. It passes those captured values
directly to the runtime, rather than invoking a closure that resolves them again.
Catalog and account telemetry reads start a short-lived native server in the
requested working directory. Ordinary execution and these reads set the native
process's `PWD` to its absolute working directory, so OpenCode expands
`{env:PWD}` in workspace configuration against the same directory as the session.
Chief disables OpenCode's file watchers for these
reads. The bridge registers its credential and Console RPCs and returns an empty
tool inventory for the observation. Ordinary execution uses its live watchers
according to the native configuration and loads the session's tool inventory.
OpenCode still loads the directory's native plugins, and can initialize its
configured MCP services during startup.
Before publication and after discovery, the source resolver is checked again;
changed launch/configuration/account identities discard the observation. The
reader can acquire the new source once. A second change fails the read. Each
required native catalog GET can repeat once after 100 ms on HTTP 502, 503 or
504. The optional plugin inventory uses its own single advisory read.

Editor, complete, advisory and routing reads use the same detailed observed
source key, including project namespaces and referenced configuration files.
Snapshots carry their acquisition identity before publication, and cache hits
must match it. The outer routing cache verifies that identity rather than
relabeling an inner result. A source change during acquisition rejects that
observation; an old same-key directory remains available on failed refresh.
See [OpenCode/Claude T3 comparison](../../../services/moku/catalog-evidence.md).

## Chief tool delivery

The plugin passes the registered root, native session, assistant
`context.messageID` and `context.id` from the tool's execute callback. OpenCode
also uses the message and call IDs together to identify a native tool event.
Refreshing a bridge registration keeps the receipt for the same delivery.
A new assistant message can reuse a call ID. A helper without a message ID
shares receipts only within its own bridge registration. The bridge resolves a known
message to its owning execution and accounts for native automatic continuations
that start between registrations. [Coordinator receipts](../../../services/moku/README.md#native-tool-delivery-and-target-receipts)

**PBT-OPENCODE-TOOL-IDENTITY** exercises in-memory tool registrations with
generated native identifiers. A read-only binding observes message and session
ownership across registrations and the scope of the message-less fallback.
[Property](tool_delivery_property_test.go)
