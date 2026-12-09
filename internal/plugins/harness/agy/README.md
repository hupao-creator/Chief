# Antigravity task Threads

The Go adapter and macOS reader share the Harness ID `agy`. Antigravity declares the ordinary Agent Thread role. Its seat appears in the dispatch row of **Settings → Chief Agent**. Selecting it enables ordinary task dispatch. The Thread's model picker offers native model IDs, including effort variants. [User guide](../../../../docs/settings.md#choose-who-coordinates-and-who-can-take-tasks)

Settings, discovery and task cards use Google’s full-color Antigravity mark. The bundled transparent 216 × 216 PNG covers the largest 72-point mark at 3×. It is rasterized from the official 180-unit SVG with a centered `20 20 140 140` viewBox around the artwork. The source SVG SHA-256 is `d775965ea1f8060538c15f758a3e22487317211fcb6051333b5e023f35aa726f`. [Google press assets](https://antigravity.google/press) · [Original SVG](https://antigravity.google/assets/image/brand/antigravity-icon__full-color.svg)

## Discovery and authentication

The host resolves `agy` in its executable search path. Discovery runs `agy acp --stdio`, sends ACP v1 `initialize` with Chief's own client identity, and checks the returned agent name and version. Supported peers identify as `Antigravity ACP Server` and report a stable version from 1.5.1 onward. Installation discovery needs no model session. A signed-out user can configure an installed target. Once the executable starts, the ACP discovery calls have a shared 20-second deadline. A catalog probe requests a separate native session.

The default global settings are `{}`. Catalog probes and task sessions use the CLI’s own account configuration. Settings normalization ignores any stored `authMethod` while preserving the model. Credentials, OAuth and credential storage belong to the user's CLI.

A successful probe publishes `cli.available`, version, executable path, model entries and current model through the workspace dispatch configuration. A successful empty list clears the choices. A failed refresh retains the previous publication. The static creation contract takes an explicit `target.agy.model`. The destination checks availability in its execution session and applies the selected ID before the prompt. The provider ultimately determines account access. [Settings](settings.go) · [Publication](../../../services/dispatchconfig/README.md)

## Account usage

The adapter reads quota when Chief calls `read_account_usage` for `agy`. Each new query resolves the installed executable, checks its version and runs `agy usage --json` for the CLI’s current account. Account queries require stable CLI 1.5.22 or later. Earlier releases return upgrade guidance. Authentication and account selection remain with the CLI. [Google CLI release](https://github.com/google-antigravity/antigravity-cli/releases/tag/1.5.22) · [User guide](../../../../docs/working-with-moku.md#check-account-usage)

After resolving the executable and its environment, the adapter allows five seconds for the version check and 30 seconds for the quota command. It accepts a successful `usage` response and keeps each enabled window with its native model group. The snapshot includes the observation time, remaining percentage to two decimal places and any valid reset timestamp. An empty or unreadable report, or one with more than 128 usable windows, yields `availability: "unknown"`. [Adapter](usage.go) · [Model quotas](https://antigravity.google/docs/cli/commands/usage/)

## Execution and permissions

One ordinary input owns one Chief execution. The adapter saves the prompt and execution ID before acknowledging admission, then runs the native process group in the Thread's effective working directory. It requests the native default permission mode, sends an empty MCP server list and advertises no client filesystem or terminal services. Text, file references, mentions and skills are sent as text. The first input creates an ACP session. A later turn uses the live native session or reopens the saved ID with advertised `session/resume` or `session/load`. Load-time history stays outside the new prompt's event window. An unfinished local turn with no surviving peer settles as interrupted when its handle reopens. [Transport](acp.go) · [Thread lifecycle](thread.go)

An ACP process can try to recover another process’s active conversation when
it starts in the same native profile. Within one adapter, a new task peer,
installation check or catalog probe therefore waits for active prompts to
finish before starting a process. A task peer holds exclusive access through
initialization and session creation or resume, then keeps shared access for
its prompt. An installation or catalog probe holds exclusive access until its
process group drains. Prompts on already initialized peers can run together.
Waiters enter in order, so later warm prompts cannot indefinitely delay a
waiting startup. Stop cancels a waiting task, and cancelling a discovery
request removes it from the queue. A failed or interrupted peer drains its
process group before releasing its reservation.

After an ACP result, the CLI can still mark a conversation as recoverable
while background work finishes or the native index updates. Before starting
another process, the adapter reads the status and `not_fully_idle` flag from
`conversation_summaries.db` for its own live prompt sessions. A running or
partially idle row delays the startup. Warm prompts can still run while the
adapter waits for that row to clear. If the index stops reporting a previously
observed busy session, the adapter retains that observation. After 30 seconds
without confirmation the waiting request fails and can be retried. Sessions
without those index fields use the ACP prompt boundary. A drained peer leaves
recovery to the native CLI. The reservations cover ACP peers launched by this
adapter instance.

The [startup recovery property](startup_property_test.go) creates a real SQLite
index beside a scripted ACP peer. It varies foreground and background activity,
row disappearance and an older schema, then counts process launches before and
after the native idle write. This exercises cancellation and native index
transitions that a single installed CLI cannot schedule on demand.

The session direction, request ID, session ID and active execution bind each update or permission reply. Assistant and reasoning chunks retain order. Tool updates merge by native call ID. A supported native permission exposes its own presented actions and warnings. Only a pending option for the matching execution can answer it. Other client requests receive cancellation or a method error. Stop sends `session/cancel` to this process and retires an unresponsive peer after one second. Session preparation is bounded at 30 seconds and prompt inactivity at 15 minutes. A pending user permission suspends the inactivity deadline. A completed or failed tool call cancels outstanding permission requests for that call ID. Other calls keep their requests and the prompt keeps its own outcome. After the ACP leader exits, the reader has 250 ms to drain final frames even if a descendant inherits stdout. A prompt without a final reply fails and clears its permissions. Stop waits for the terminal write and reports a rejected commit. The handle retries that terminal write on the next Stop, Close or Send. An unconfirmed process-group drain retains the peer and blocks replacement. [Events and permissions](events.go)

Stop takes ownership of the outstanding permission replies, writes a `cancelled` outcome for each, then sends `session/cancel`. A user answer or terminal tool update that already consumed a request keeps its wire outcome. Concurrent Stop callers join the same execution. A permission arriving while Stop is in progress receives an immediate cancelled reply. A failed write for an outstanding permission surfaces to Stop after cleanup. [ACP cancellation](https://agentclientprotocol.com/protocol/v1/prompt-turn#cancellation) · [Wire replay](../../../../tools/verification/pbt/README.md#adapter-protocol-regressions)

A completed shell tool with a reported nonzero exit code appears as failed. Its enclosing prompt keeps its own outcome. A permission request shows the supplied command, including multiline input. When the request carries only the call ID, Chief uses the input from the matching tool update in that execution. The [ACP tool update property](tool_update_property_test.go) exercises partial frames, multiple simultaneous tool calls and both native spellings of the command and exit-code fields.

Normal completion, cancellation and errors map to Chief's completed, interrupted and failed states. If the CLI exits with a positive status before answering an ACP request, the failure includes that status. Native stderr can contain sign-in details and stays private. On `end_turn` or an unexpected ACP disconnect during a prompt, the adapter also checks for a new terminal error step (type 17) in this session's native SQLite trajectory under `~/.gemini/antigravity-cli/conversations`. The read-only query is limited to the last index and type. With an inaccessible or changed trajectory schema, classification falls back to the ACP result. An engine that reports a provider failure solely as successful text can then appear completed. [Outcome reconciliation](outcome.go)

The v1 state retains the native session ID, each execution's model, input, public status and ordered blocks. New manual follow-ups keep their Chief message row ID. Older v1 turns use the original execution-derived display anchor. Overview receives an excerpt, the manifest lists turns, and the turn and execution scopes return exactly the requested execution. The macOS reader uses the shared conversation and Markdown layout. Independent history questions, forks, active-only steering, native question forms, inline media and detached command/subagent lifecycles have no implementation in this adapter. [State projections](state.go) · [Reader](../../../../app/macos/Sources/Plugins/Harnesses/Agy/AgyThread.swift)

## Verification

The [dispatch replay](../../../../tools/e2e/README.md#antigravity-task-dispatch) runs the installed Codex and Antigravity binaries with two deterministic loopback model peers. It checks published options, a non-default model, native events, follow-up and restart, file effects of grant and denial, Stop and failure. The settings checks cover role admission and recovery of active and retained preferences from a stopped profile containing an ordinary AGY Thread. The macOS option compares both rows and both independent background pickers with the installed roster, saves the target and opens its saved card and execution. [Property inventory](../../../../tools/verification/pbt/README.md)
