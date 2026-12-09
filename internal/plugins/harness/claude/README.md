# Claude Harness

Turn state version 2 uses one authoritative current row per activity,
interaction and notice. The chronological timeline stores only stable
`activityId`, `interactionId` or `noticeId` references for those entities, so a
repeated update never appends another copy of its payload. Pending interaction
actions, input and validation schemas remain on the current interaction because
they are actionable data. Assistant and reasoning bodies appear only in the
timeline (no aggregate `text`/`reasoning` duplicate); summaries, search and
completed replies derive from that single representation. Plans and usage remain
current turn fields rather than timeline snapshots; diffs are not retained in
this reader state. The current turn decoder accepts version 2 with entity references. Fork history resolves the
referenced entities into its separate read-only inline shape.

Claude batches streamed `content_block_delta` frames for 50 ms. An intervening
non-delta frame flushes a pending prefix, and a terminal outcome commits the
settled turn. Frames such as `system/hook_progress` and `diff_update` can leave
the canonical snapshot unchanged. The [Runtime's snapshot contract](../../../core/runtime/README.md#repeated-harness-snapshots)
preserves the durable revision when that snapshot is submitted again. The
[SQLite replay](../../../../tools/verification/runtime-performance/claude-writes/README.md)
measures WAL traffic from a deterministic Claude stdio peer in a fresh profile.

Native message IDs and thinking-block indexes delimit reasoning paragraphs.
The parser reconciles text and thinking by native message ID and block index. An authoritative full block replaces its streamed prefix in place, including corrections received after a tool starts. Only the first nonempty chunk of a new thinking block inserts a blank line, respecting
existing newlines. Streamed and completed-message-only input share this rule;
duplicate completed messages do not repeat text. The resulting timeline feeds
both live foreground/Overview and persisted history. Already concatenated text carries no information for reconstructing paragraph
boundaries; the reader does not infer missing boundaries.

Exact execution forks accept `{executionId}` beside the existing checkpoint
selector (mutually exclusive). The adapter retains the public prefix and
resolves the final assistant's API message ID to its native transcript UUID in
that source session, then uses the existing `--resume-session-at` fork path.
Unavailable native history/checkpoints fail without sending. See
[Report continuation](../../../../design/reading.md).

Checkpoint and execution fork history resolve selected timeline references
against the turn's current entity tables rather than replaying per-checkpoint
entity revisions. An activity or interaction that began before the selected
checkpoint but finished later therefore appears in its final state; running and
pending entities still become cancelled. `review` and `error` are canonical
latest-only markers: replacing either after the selected prefix means the fork
does not inherit the earlier revision.

[Role session identity](role_identity.go) binds the launcher and Claude
configuration directory to the selected backend’s credential and endpoint.
The native login report, read with the same bare-mode selection, supplies the authentication
method, principal when available, and native configuration and projects paths.
A role stores only the resulting digest.

[harness.go](harness.go), [session.go](session.go) and [transport.go](transport.go) adapt the installed Claude CLI's stream-json protocol. Claude owns native account/model configuration and conversation history. Chief supplies admitted inputs, public observations and scoped tool injection.

Installation owns the shell pipeline's process group and both output readers. Cancellation and leader exit drain descendants with bounded TERM/KILL cleanup
before returning; uncertain cleanup remains an error. Combined captured output
is limited to 8 MiB, and cancellation, output-limit and nonzero-exit failures
remain observable.

[settings.go](settings.go) owns model, thinking/effort and permission-mode validation. An explicit thread effort takes precedence over inherited environment configuration; unsupported choices are rejected rather than silently omitted or replaced. Empty profiles are accepted for initialization, while execution still requires a resolved valid configuration.

[environment.go](environment.go) builds the selected execution environment. The native tool bridge preserves the supplied schemas and validates business arguments at the target boundary. Exclusive sessions restrict ambient tools/configuration. Permission guidance is supplied by the Harness that implements it, rather than asserted by generic Core prompts.

The MCP bridge associates cancellation and duplicate requests with decoded JSON
string identifiers, preserving the native identifier in responses. Closing the
bridge stops admission, cancels active calls and waits for their resource cleanup
before returning. Tool implementations must observe their cancellation context.
Native request cancellation and deadlines cover both waiting to write and blocked
stdin writes. Cancelling a queued frame leaves the active write intact; cancelling
an incomplete frame closes its pipe so later frames cannot reuse partial JSON.
Cancellation racing with a fully written frame preserves the pipe for later
commands; native pipes use write deadlines to distinguish those outcomes.

During initialization, an unscoped native error result can reject the handshake.
The adapter returns its diagnostic without writing a prompt. A nonzero child exit
reports its exit status and available stderr. Empty successes and results for an
unadmitted user-message UUID cannot settle a turn.

The shared [generated metadata policy](../../../core/plugin/README.md#generated-metadata) supplies durable title/emoji updates independently of execution state.

Claude publishes the model and effort choices from its settings presentation.
Ordinary dispatch sends explicit model and thinking choices to Claude, including
a custom model absent from the latest publication.

## Native configuration controls

The [native Claude settings view](../../../../app/macos/Sources/Plugins/Harnesses/Claude/ClaudeSettings.swift)
reuses the settings page's group, defaults toggle, select, input and notice
components. Model, reasoning and permission choices use the same select surface.
Choosing a custom model opens a text input. A saved model outside the
native catalog remains editable once the editor loads its model choices.
Menu action tokens are separate from native
model identifiers, and catalog selections retain the exact identifier.

Thread thinking choices and execution-profile effort remain distinct contracts.
Changing a model still clears incompatible dependent choices, incomplete execution
profiles stay local until complete, fixed-capability models need no effort, and
unknown capabilities defer confirmation to native execution-profile capture.
For ordinary threads, the Claude creation schema tells Chief to omit
`permissionMode` unless the user asks for a specific mode. Its schema default
comes from the ordinary thread profile (initially `auto`). An explicit choice,
including `acceptEdits`, takes precedence. The adapter saves the resolved mode
and passes it to Claude Code as `--permission-mode`. The thread settings editor
shows the saved request. When a native `system/init` reports another mode for
a run requesting `auto`, the turn records a configuration error naming the
reported mode. The native result determines the execution outcome.
Claude Code owns permission decisions and enforcement.

Execution-profile capture accepts an unadvertised or unknown-capability concrete
model only after native `get_settings` confirms the applied model and any selected
effort. It retains the observed effort, or omits it when native settings omit it,
without assigning a thinking capability to the catalog. Known effort lists and
explicit `supportsEffort=false` remain authoritative; disabled models, invalid
applied efforts, native mismatches and catalog acquisition failures reject the
capture. The editor's unknown-capability notice remains visible. Ordinary Thread
creation passes the supplied model and thinking choice to Claude Code. For
example, Claude can resolve a model alias to a concrete model identifier.

The thread directory uses the latest settled, non-error assistant message.
Text tool results and native failures remain on the activity for their call ID.
A Workflow can retain both its descriptor for the card and its output for the
reader. The shared activity row presents that output in the execution work.
[Thread Markdown](../README.md#thread-markdown)

## Initial response cards

The overview renderer supplies `initialResponseScope`, computed from the full
execution index and fork/history provenance before compaction. This fixed-size
fact is projection-only and never enters canonical session state. Native cards
use it for ordinary threads with zero or one execution; eligible agent content
retains its existing precedence. Other scopes omit the field.

Settings catalog reads share a bounded 45-second native initialization per
executable/cwd/environment/configuration generation. Successful catalogs retain
five-minute freshness; cancellation belongs to each reader, and the final reader
cancels an unfinished process. Closing the Harness joins these probes. A refresh
supersedes only its own key and failed/empty catalogs cannot replace a success.
Native config/credential file metadata and the environment partition the cache;
no credential or account snapshot is persisted. The login Keychain generation
participates when the account may depend on it. A nonempty
`ANTHROPIC_API_KEY` or `ANTHROPIC_AUTH_TOKEN` in the merged native settings
and launch environment excludes the shared Keychain generation when no
`CLAUDE_CODE_USE_*` mode is active. If any settings
input cannot be inspected as a regular JSON file within 4 MiB, the lookup
retains the Keychain dependency. Global state comes from `$CLAUDE_CONFIG_DIR/.claude.json`
when redirected and `$HOME/.claude.json` otherwise. A source change during initialization retries
once; a second source change leaves the catalog unavailable. Execution capture continues to
confirm effective settings through its own native session.

No settings-performance replay for this Harness is configured in this source tree.

Turn-scoped reader projections omit plan steps, explanations and timeline markers,
including inherited history, before native transport encoding. Canonical state,
overview, context and full/execution projections retain those facts. Required
empty plan arrays keep the native state contract valid. The
deferred turn projection retains failed activity labels and details, including
inherited history, so error visibility does not require loading ordinary work.

Lightweight deferred execution projections record nonempty activity `detail` by
native activity ID before stripping its body. The native Agent reader uses that
presence to distinguish completed no-output Hook bookkeeping from actual output;
canonical activity state and full execution content remain unchanged.

Inherited activities have no embedded activity id; deferred output presence uses
the enclosing timeline item id so unrelated empty Hooks cannot share a marker.

This Harness does not advertise `ThreadCapabilities.FollowUpOnly`: its native
input protocol has no proven atomic active-only condition. Lazy Moku notices
therefore wait for the next independently triggered input and travel with its
system context, even while this Harness is running. An explicit follow-up-only
Send returns `ErrFollowUpUnavailable` before retaining or dispatching anything;
ordinary inputs keep their existing behavior.

A replayed root user frame or a root `command_lifecycle` event in the
`started` state acknowledges the matching submitted prompt UUID. The CLI
can omit the user replay. Once acknowledged, the prompt can receive assistant
output and its correlated result settles the turn. A queued command or a
start for another UUID does not acknowledge it.

A follow-up enters the turn history when Claude has reserved its input
boundary. If the latest run succeeds before Claude retains or writes the
follow-up, the adapter confirms the durable success and returns
`ErrExecutionEnded`. Runtime can reserve one successor for that input.
A failed or interrupted run keeps its original result and the unaccepted
follow-up returns an error. A later submission can start a new run.

### Native session ownership

The first running snapshot records the attempted native session ID on the turn.
A matching `system/init` or a result joined to an admitted input UUID establishes
the primary session and consumes a pending fork. The initialization control
reply and local stdin write alone leave the launch unconfirmed. An independent
send after an unconfirmed exit opens a fresh ID or uses the saved fork source
and checkpoint. A confirmed session remains resumable after an ordinary error.
The launch ID and input checkpoint remain available when delivery is uncertain.

A terminal result with `stop_reason: "refusal"` retires its native session.
When a failed result omits its stop reason, a native no-fallback notice naming
the same session and admitted user UUID supplies the refusal evidence.
The result and retirement are committed together. Closing the CLI drains its
queued events. The next independent input starts a fresh native conversation
in the same Chief Thread, including after reopen. The refused input is never
automatically resubmitted. Assistant refusal frames, fallback notifications
and error prose alone do not retire a session. Each selected execution or
checkpoint forks its own native transcript. A read spanning multiple native
sessions uses the retained Chief Thread snapshot. A read that ends in a
structured refusal returns that error without retrying the question.

Version 2 records without per-turn native IDs use their saved primary session.
Replacing it preserves that association for historical forks. On open, a legacy
launch ID can be dropped when all turns failed before a checkpoint and there
is no fork or native runtime evidence. A historical error message alone cannot
establish a terminal refusal.

Native-history recommendations exclude the primary session, every retained
turn session ID, and source IDs in persisted forks. The runtime stores hashed
exclusion keys before replacing or clearing their Chief records. [History
sampling contract](../README.md#原生历史与团队建议)

Cancelling the first commit releases its tool context. If the commit reply is
lost, the adapter reads the durable state and settles any published attempt
before returning the error. The first accepted goal input carries `/goal`.
The [first-commit property](../../../../tools/verification/pbt/runtime/claude_turn_commit_property_test.go)
orders cancellation, shutdown and commit against real SQLite. The
[session recovery property](../../../../tools/verification/pbt/runtime/claude_session_property_test.go)
checks launch arguments, native writes, retained failures and fork ownership
against a stream-json peer and a store with injectable acknowledgement loss.

The [headless terminal-admission property](../../../../tools/verification/pbt/headless/README.md#voice-and-transition-matrix) holds an ordinary Thread's completion notice at its destination. It observes one native write and one public user message when a typed Chief request arrives before, during or after successful settlement.

`search.go` supplies completed-execution public passages with their execution IDs
for Moku grep. Existing index text joins the same passages, preserving its prior
exclusions. This extracts only retained Chief state, not complete native history;
see the [search contract](../../../services/threadsearch/README.md#moku-deterministic-grep).

Reasoning usage totals are recomputed from the parser's replacement map keyed by
native message ID, not added from cumulative turn snapshots. A reported usage
sample without reasoning usage suppresses the reasoning total; absent/null
thinking-token metrics do not become zero. The reader uses the persisted turn
aggregate for live and historical execution summaries. In-flight unreported
usage is not estimated.

Claude uses the native per-model `model_usage_since_last_result` costs when
available. For CLI results that provide only the cumulative `modelUsage`
balance, each accepted result contributes the observed per-model increments
to its execution and to eligible native-account telemetry. Replayed results
for settled inputs are ignored.
When resuming, the adapter reads the latest complete `cost-state` row in the
last 2 MiB of the working directory's native transcript, matching its session
ID. Claude versions before 2.1.277 start their resumed
process counters at zero. Missing transcripts, hashed project directories
(longer than 200 characters), checkpoint forks and interruptions can leave the
starting balance unknown. A newly observed balance then establishes the next
comparison. A missing or decreasing model counter also needs a fresh comparison.
An execution with an unmeasurable result omits its aggregate cost. Generation
token counts remain independent of these balances.

From repository root, `./scripts/go.sh run ./tools/e2e/claude-stdio` exercises
the [external stdio peer](../../../../tools/e2e/claude-stdio/peer.py) with a
temporary profile. The [replay](../../../../tools/e2e/claude-stdio/main.go)
checks startup diagnostics and completed execution costs across consecutive
inputs, missing and decreasing model counters, stale results, and native
process restarts with matching, foreign, missing or old-version baselines. It
also checks explicit per-result reports, including an empty report of zero cost.

Compact renderer thread manifests retain one bounded (600-character) assistant
timeline item per execution for history summaries. Catalog Overview retains the
same bounded assistant body for exact historical executions, including failed
and interrupted replies, and prefers an assistant reply over a later reasoning
segment. Native `executionPreview` pairs that execution's timeline excerpt with
its own timestamps and does not reintroduce an aggregate `text` copy. Prompt,
reasoning and tool-payload admission is unchanged; no latest-execution fallback
is used for historical references.

Discovery rejects results when tracked native configuration files change during
the probe. After the native process closes successfully, a reader can acquire
the current configuration and executable once more. A second change fails the
read. A matching cached inventory can satisfy the new acquisition.

The [configuration module](../../../services/dispatchconfig/README.md) publishes
this adapter's ordinary settings options. The provider can use native discovery
caches internally. A missing inventory does not prevent Chief from starting.

Shared `readCatalog` does not query/reject gateway completeness. Initialization
models are usable for routing and ordinary selection; a gateway timeout or a
stable list is not promoted into proof of remote completeness.

Native enumeration evidence is described in the [catalog guide](../../../services/moku/catalog-evidence.md).

## Chief tool schemas

Chief publishes MCP input schemas with no root `allOf`, `anyOf` or `oneOf`
so Claude Code can advertise every Chief tool with an empty feature-flag cache.
The `create_thread` schema uses its required `worktree` boolean to select the
`cwd` or `worktreeName` constraint. The choice of exactly one Harness stays
inside `target`. The bridge translates the root `oneOf` on `send_to_thread`
to preserve its exclusive choice between a single Thread ID and a target list.

## Chief tool delivery

The MCP helper forwards Claude's `_meta["claudecode/toolUseId"]` on
`tools/call`. Chief scopes it to the owning coordinating Thread and execution.
A new helper can therefore recover the receipt for the same native tool use.
For a peer that omits this field, the fallback is the typed JSON-RPC ID on that
stdio connection. A new connection has its own ID namespace. Numeric and string
IDs remain distinct. Each activated bridge captures its owning execution for
the lifetime of the HTTP call. [Coordinator receipts](../../../services/moku/README.md#native-tool-delivery-and-target-receipts)

**PBT-CLAUDE-TOOL-IDENTITY** passes generated tool-use and RPC IDs through
the MCP handler and an in-memory HTTP bridge. Its read-only binding observes
the execution and delivery key across stdio namespaces and RPC ID types.
[Property](tool_delivery_property_test.go)
