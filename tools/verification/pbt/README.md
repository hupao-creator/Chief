# Property checks

The main boundary is the Go runtime: `core/runtime` owns admission and durable
application state; `services/moku` owns coordination, the admission queue and tool
lifetimes; `core/store` supplies atomic persistence and lifecycle consumption.
Composition connects these owners to Harnesses, applications and HTTP. “Moku
runtime” is this cooperating boundary, not every package or just Moku's prompt.

Properties call production implementations with generated domains and invariant
oracles. Scripted peers control native outcomes without implementing host rules.
No ordinary example/table tests are included. Reduced counterexamples are replay
corpus inside generated properties. UI interaction belongs to e2e and experience
timing to benchmarks. Process deadlines are hang guards, not experience targets.

## Contract map

Owning module docs define current semantics and detailed bounds. The executable
[inventory](properties.json) ties contracts to exact entry points; the runner
selects only these entries and requires evidence that they actually ran.

| Property ID | Contract and generated domain | Oracle / boundary |
| --- | --- | --- |
| PBT-GIT-RANKING-BUDGET | [Git worktree statistics](../../../internal/plugins/applications/git/README.md). Generate tracked path and line counts and a sequence of observations during a stalled metadata lookup. | Cancelling the first observation releases its caller. Later observations retain the numstat totals and omit file rows until the worker drains. The next ranking reads the real file. Controlling metadata completion isolates an OS stall that an ordinary working directory cannot reliably reproduce. |
| PBT-WORKSPACE-OBSERVATION | [Workspace settings reads](../../../internal/services/workspaces/README.md#continuing-a-task). Issue and reuse an ordinary directory observation, then change the owner, path, manager, release state or reset generation. | A matching observation resolves the original path. Released, reset and foreign observations are rejected. |
| PBT-UNPUBLISHED-WORKTREE | [Worktree allocation](../../../internal/services/workspaces/README.md#worktree-names). A real post-checkout hook captures the registry before proof publication. Reopen each registry through Runtime’s startup recovery without a Thread, then retry the name. | A matching saved Thread resumes the original checkout. An unpublished registration preserves the owner evidence, denies writes and reserves its name. Directory identity, detached commit and tracked and untracked edits survive the retry. |
| PBT-TAG-IDENTITY | [Tag identity](../../../internal/services/taglabel/README.md). Vary equivalent spellings, restore colliding legacy IDs, then race two classification writes at one revision. | Equivalent names share a slot. A fifth distinct name fits, a sixth is rejected, and both legacy members retain their assignments. A stale writer retries against the new revision. |
| PBT-MOKU-TAG-FILTER | [Chief task listing](../../../internal/services/moku/README.md#tools-and-creation). Query the published task listing with equivalent Unicode spellings. | The result includes both legacy members, with each matching task counted once. |
| PBT-GIT-MONITOR-RECEIPTS | [Git monitoring](../../../internal/plugins/applications/git/README.md). Restart the real monitor over an isolated Git repository for 1–4 unchanged observations, then change a file. | SQLite keeps its revision across unchanged polls and publishes the changed worktree. One explicitly identified command retains its replay result and rejects conflicting input. The poll-completion observer synchronizes the real participant and host independently of the five-second sleep. |
| PBT-MOKU-WORKSPACE-HINT | [Outgoing workspace context](../../../internal/services/moku/README.md#context). Generate seven to eleven same-scope directories with tied timestamps, an archived task, a duplicate and a foreign directory. | The real send context retains the newest eight distinct directories in stable order, flags truncation only when another match exists and bypasses the summary source for explicit mentions or an unfiltered message. |
| PBT-GIT-MONITOR-DIRECTORIES | [Git monitoring](../../../internal/plugins/applications/git/README.md). Generate shared tasks in two base scopes, including an archived member. Roll back a move, delete members through the last reference and restore a removed worktree at a new base. | Global and bound reads return the sorted, unique effective directories of the ordinary task list after each change. |
| PBT-REPORT-QUOTA-RECOVERY | [Report background delivery](../../../internal/plugins/applications/report/README.md). Generate a cooldown and reopen time. Recover SQLite while running, after native failure and after scheduling. Change the profile and enqueue another completion. In a parallel-consumer scenario, disable and re-enable Report after one or two ordinary failures and a quota terminal. | The production Report runner retains its batch, waits until the deadline and completes it with its original profile. The next batch uses the updated profile. A transient failure retries normally. A pause preserves the previous ordinary-failure count while Tag can retry and settle its own work. Go’s virtual clock controls time and a deterministic peer supplies native observations, including a reconciliation on reopen. |
| PBT-OPENCODE-QUOTA-COOLDOWN | [OpenCode native failures](../../../internal/plugins/harness/opencode/README.md). Generate terminal errors, identical display text, native timestamps, retry hints and matching or conflicting idle snapshots. | The native event handler and restart reconciliation preserve the original deadline for an identified root execution. Child and stale events, other error types and conflicting snapshots cannot attach a deadline. Public execution and renderer output keep their existing fields. The peer supplies native protocol frames and HTTP responses. |
| PBT-REPORT-TAG-UPDATES | [Report source updates](../../../internal/plugins/applications/report/README.md). Start with older shared bindings, edit a pair of sources, repeat an edit, clear a live source, remove another, and run a full refresh. | Each touched Report advances once per real change, untouched Reports keep the same bytes, and missing sources retain their semantic history. |
| PBT-REPORT-HISTORICAL-TAGS | [Report source tags](../../../internal/plugins/applications/report/README.md). Read a Report with an absent, empty or populated decoration map, then refresh after source removal. Supply null and incorrectly typed entries to the record parser. | Valid records retain their original names and map shape through refresh. Missing or unsupported icons use 🏷️. Explicit null and invalid types fail validation. |
| PBT-OPENCODE-FORM-EMAIL | [OpenCode form answers](../../../internal/plugins/harness/opencode/README.md). Generate dotted Unicode addresses and invalid variants in required and optional fields, including default, absent and explicitly empty answers. | The form parser and Core preflight agree with the adapter. Its serialized HTTP request retains the accepted address byte for byte. A rejected answer sends no request. |
| PBT-RUNTIME-TAG-MEMBERSHIP | [Tag classification](../../../internal/core/runtime/README.md#tag-classification-state). Generate two to four existing assignments and create, rename or merge a semantic tag into the folder name. | Check the committed pool and assignment identities through the Runtime statusbar. Covers persisted multi-tag records that the current single-assignment API cannot create. |
| PBT-APPLICATION-START-GENERATION | [Application host lifecycle](../../../internal/hosts/applicationhost/README.md#verification-boundary). Generate failed starts and delayed cleanup requests from their owners after a restart. | Each failed start drains its participant. The successor stays usable until public Stop cancels it and waits for its participant and admitted operation. Direct replay exercises the owner check behind the serialized production entry points. |
| PBT-RUNTIME-FACTORY-RESET | [Shutdown and history reset](../../../internal/core/runtime/README.md#shutdown-and-history-reset). Reset a running task while a scripted peer publishes a second settlement with a generated terminal status and a finish time 1–1000 ms later. Vary whether native close fails. | Preparation waits for close, preserves the first durable outcome and succeeds only after clean shutdown. |
| PBT-PROFILE-RESET-PREVIEWS | [Factory reset](../../../internal/platform/profile/README.md#factory-reset). Generate valid draft preview files plus absent, writer-named, symlinked or unknown residue in the preview tree. | Reset selects the writer's `.UUID.tmp` atomic-write residue and valid previews, and still refuses unknown files or directories. A physical crash between writing and rename cannot be scheduled by an ordinary interaction. |
| PBT-RUNTIME-HISTORY-READ | [Thread command ownership](../../../internal/core/runtime/README.md#coordination-state-lifetime). One silent reader with or without a retirement error and 1–10 concurrent callers with independently generated deadlines of 1–89 seconds | Each queued read expires on its own budget. The native owner expires at 90 seconds, discards a late answer and releases the command lease. Only its caller receives its retirement error alongside expiry. The scripted Harness and virtual clock isolate these races. |
| PBT-RUNTIME-ADMISSION | [Runtime](../../../internal/core/runtime/README.md) with 1–25 native accept/reject/end/failure/cancel actions followed by Moku stop requests and two public follow-up/Stop pairs | Exact retry permission, execution identity, one event per acknowledged input, acknowledged or stale stops, direct input source and terminal attribution before/after the native Stop response in real Runtime + SQLite |
| PBT-RUNTIME-SNAPSHOT-RETRY | [Repeated Harness snapshots](../../../internal/core/runtime/README.md#repeated-harness-snapshots). Generate public or private owners, 1–7 transcript edits, 1–5 repeats and three terminal outcomes. | Exact retries retain the SQLite revision and acknowledged bytes. Each transcript edit and first settlement advances the store once. A live owner cannot rewrite the terminal and a revoked owner cannot acknowledge an identical snapshot. |
| PBT-SETTINGS-REPEATED-SAVE | [Settings admission](../../../internal/core/runtime/README.md#settings). Generate saved choices, pause a rejecting validator across a newer commit, and let a validator rewrite the repeated draft during admission. | Stale callers receive the committed choices and revision. A rewrite validates once and commits once after admission. |
| PBT-RUNTIME-SETTINGS | [Settings admission](../../../internal/core/runtime/README.md#settings). Initialize a missing profile, reopen a saved profile twice per registration batch (zero, one, then two new Harnesses), and generate 1–6 public routing saves, optional Claude model edits and default or pinned-profile reads, replying before commit, after commit or cancelling | A read accepts the same choices across Claude normalization and JSON key reordering, rejects a superseded source and can cancel independently. Each save alone advances the settings revision. The [HTTP measurements](../local-http/README.md) exercise the transport separately. |
| PBT-RUNTIME-ROLE-SETTINGS | [Settings admission](../../../internal/core/runtime/README.md#settings). Generate 1–4 Harness slots, a selected Harness, an optionally missing slot and retained independent choices. Preview both roles, race two same-revision saves, then retry the loser. A separate exclusive-tools adapter declares just one generated background role. | Preview uses the role workspace and correct retained or Chief source without writing. Save rejects unknown Harness IDs, performs no native snapshot calls, and publishes one winner with a usable conflict receipt. Retrying preserves both roles. A later cold initialization captures only the missing selected slot. Preview and selection honor the declared role, including a retained independent preference. |
| PBT-MOKU-WORKTREE | [Workspace removal](../../../internal/services/workspaces/README.md#explicit-removal). Generated order of content, index, file type, conversion and lock cases, including equal-size edits with restored mtime | A follow-up after branch attachment preserves local edits, the ref and its commit. Attached HEAD receives no additional writable roots. Admission preserves generated operation markers. The injected Chief tool preserves private recovery commits, direct shared refs, the index and other workspace users. Git permission failures leave either the checkout or the registration behind. Retries across restart preserve sibling registrations. The domain includes repository names with spaces and embedded newlines, committed cwd renames, empty directories with and without verifiable birth time, byte-identical and changed text, multi-row fetch history, SQLite and registry write faults and name reservation in disposable repositories and profiles. |
| PBT-MOKU-CLAUDE-TOOLS | [Chief tool schemas](../../../internal/plugins/harness/claude/README.md#chief-tool-schemas). Generate direct and deferred target inventories, an enabled or absent account usage reader, valid, missing or malformed worktree choices, optional cwd (including trailing whitespace and literal backslashes) and absent, blank or named worktree labels. | The account usage tool appears when its reader is present. Every published Chief tool passes Claude's root keyword restriction. The advertised creation schema and server parser enforce the workspace choice on these inputs. The parser retains the exact selected path. |
| PBT-MOKU-OUTBOX | [Runtime](../../../internal/core/runtime/README.md): 1–12 rounds of 1–10 lazy/waking arrivals, attempts, rejection/acknowledgement, reopen/reconcile | Stable order, atomic uncertainty fences, exact-batch removal, late arrivals retained; not scheduler wake behavior |
| PBT-DISPATCH-ADMISSION | [Moku creation](../../../internal/services/moku/README.md), unavailable OpenCode directory and generated native outcome | Actual injected tool dispatches once, retains the created Thread identity and reports the destination result |
| PBT-DISPATCH-PUBLICATION | [Dispatch configuration](../../../internal/services/dispatchconfig/README.md), two-provider update/restart traces | Latest visible choices, successful empty, late completions, failed refresh, notifications and private-field exclusion |
| PBT-DISPATCH-OPTIONS | [Adapter dispatch](../../../internal/services/dispatchconfig/README.md), generated unpublished IDs and native selectors | Five production adapters encode the request with discovery offline and reject launch overrides. Antigravity also rejects caller-selected authentication methods and permission modes |
| PBT-DISPATCH-LIFECYCLE | [Moku delivery](../../../internal/services/moku/README.md), active/idle/waiting transitions and changes to selected options | Natural input gets the latest publication. Live delivery targets only the matching capable execution |
| PBT-MOKU-SEND | [Follow-ups](../../../internal/services/moku/README.md#follow-ups-to-ordinary-threads): permuted running, terminal, waiting, missing, Chief and Chief history targets with repeated IDs, generated prompts and malformed calls | Injected binding and real Runtime + SQLite preserve first-occurrence order, one durable admission per successful ID, execution identity, partial outcomes in the transcript and the flat legacy acknowledgement. Invalid requests admit no input. A permuted commit to the ordinary, current Chief and retired Chief Threads also checks that generic and Chief-only listeners receive their exact durable revisions and own their session-state bytes. The native provider and model's choice of tool arguments are outside this property. |
| PBT-MOKU-TOOL-DELIVERY | [Native tool delivery](../../../internal/services/moku/README.md#native-tool-delivery-and-target-receipts). Generate concurrent duplicate and independent deliveries to repeated, missing or ordinary targets with generated prompts and malformed calls. | Injected binding and real Runtime + SQLite admit each target at most once per receipt, keep first-occurrence order and execution identity, and distinguish rejected delivery from unknown native outcomes. The native provider's tool-argument choice is outside this property. |
| PBT-MOKU-TOOL-INTERRUPTION | [Native tool delivery](../../../internal/services/moku/README.md#native-tool-delivery-and-target-receipts). Kill a child process before send, between the native write and admission, and after admission, at generated positions in a batch. | Reopened receipts retain the child and execution identity: untouched inputs are `not-called`, writes without admission are `uncertain`, and acknowledged inputs are `accepted` with the native message count. |
| PBT-MOKU-TOOL-SAVED-RECEIPTS | [Native tool delivery](../../../internal/services/moku/README.md#native-tool-delivery-and-target-receipts). Seed current and Alpha-shaped persisted receipt rows with permuted targets and generated statuses or missing native facts. | Opening and reading the saved facts preserves receipt identity, status, partial results and legacy transcript decoding without requiring a native handle. |
| PBT-RUNTIME-CLAUDE-ADMISSION-SETTLEMENT | [Claude execution](../../../internal/plugins/harness/claude/README.md). Generate native failure reasons carried in either a result string or an errors array. A stdio peer settles the initial input while a follow-up waits for a settings reply, and waits for its SQLite publication. | The public Runtime preserves the first failure, reports the unadmitted follow-up and admits a subsequent input on the same thread. The fixture controls native frame order and exercises the production Claude adapter and Store. |
| PBT-CLAUDE-TOOL-IDENTITY | [Chief tool delivery](../../../internal/plugins/harness/claude/README.md#chief-tool-delivery). Generate pipes, wire request IDs and native tool-use IDs, including missing or repeated identities. | The bridge forwards one stable delivery key and call ID per native invocation, so duplicate or reordered wire calls cannot collapse independent tool calls. |
| PBT-OPENCODE-TOOL-IDENTITY | [Chief tool delivery](../../../internal/plugins/harness/opencode/README.md#chief-tool-delivery). Generate session, assistant-message and tool-use identities across overlapping bridge registrations. | Each native call keeps its own delivery key and call ID; a late completion from an older registration does not overwrite a newer call. |
| PBT-MOKU-GLOBAL-VOICE | [Chief voice admission](../../../internal/services/moku/README.md#global-voice). Repeated utterances on a non-Codex peer, successful and failed Talk, interleaved typing, stop, competing calls, cancelled waiters during native teardown and replacement calls. | Match persisted handoffs to the destination execution, check the public conversation for each successful Talk, observe target failure and cancellation, and check that ending media leaves accepted work active. |
| PBT-CODEX-VOICE-STARTUP | [Native relay](../../../internal/plugins/harness/codex/voice/README.md). Vary the native V3 inventory, preferred model, advertised default and missing thread, provider, model or permission confirmations. | Verify the admission decision and the isolated request sent to the peer. An installed real account only exercises its own current catalog. |
| PBT-CODEX-VOICE-HANDOFF | [Native relay](../../../internal/plugins/harness/codex/voice/README.md). Generate SDP/start order, repeated text and IDs, overlapping utterances with reordered and blank completions, one to four stalled segments alongside a queued completion and an active transcription, foreign threads, backing receipts, native acknowledgement events, destination rejection and native disconnect. | Exercise the running relay at its RPC boundary. Check ordered admission on the same call after expiry, progress extending a segment’s deadline, ignored late completions, continued admission during an open acknowledgement, no outbound speech RPC, and destination failures fenced by handoff identity and cancellation. Deliberately delayed and duplicate delivery exposes mistakes a live account replay cannot schedule. |
| PBT-MOKU-RESEND | [Chief failure replies](../../../internal/services/moku/README.md#chief-failure-replies). Vary Unicode input, Super Thread scope and 2–6 competing retry clicks after a host open failure. | The original structured file reference and context reach native admission exactly once. A still-unavailable host leaves the failure ready. The public conversation excludes private diagnostics and resend payloads. [Property](runtime/moku_resend_property_test.go) |
| PBT-MOKU-CONVERSATION | [Chief conversation](../../../internal/core/runtime/README.md#chief-conversation) and [Talk](../../../internal/services/moku/README.md#talk). Generate 1–90 historical rows with time ties, repeated and long Unicode text or file-only submissions. Reopen an Alpha SQLite record with a legacy note, then admit a user message and repeated and multi-link Talk replies. Exercise the exact code-point limit and one above it with Latin, Han, emoji or combining scalars, and two versus three explicit breaks with CRLF and generated Unicode separators. | Check the admitted user row’s command identity and compare dialogue pages across a retained session, SQLite reopen, another profile and explicit reset. The tool and schema agree on admission, rejected replies never enter dialogue, and the catalog keeps the latest successful Talk verbatim. A seeded historical reminder stays in the stored audit after reopening and remains outside the later-execution catalog preview and dialogue. |
| PBT-MOKU-SCOPE | [Moku](../../../internal/services/moku/README.md): two owners, 1–12 executions, permuted/duplicate callbacks and configuration installs | Highest observed owner revision controls tools; retired scopes cancel |
| PBT-MOKU-QUEUE | [Moku](../../../internal/services/moku/README.md): 1–8 cohorts of 1–12 waiters and cancellation subsets | Cancelled waiters release behind held owner; surviving admission is exclusive; queue reusable |
| PBT-STORE-SNAPSHOT | [Store](../../../internal/core/store/README.md): 1–80 transactions, overlapping ASCII/Unicode/long prefixes, puts/deletes | Independent map oracle for exact prefix/diff results and snapshot immutability |
| PBT-STORE-STREAM | [Large records](../../../internal/core/store/README.md#large-records), Alpha v1 fixtures, 2–7 concurrent appenders, variable-length edits, SQL failure, retry and child exit | Every acknowledged revision has the expected bytes, including whitespace and Unicode. Reopen recovers a stream fragment and its receipt together. A WAL cut before the complete commit frame recovers the prior revision. Malformed chunk sequences fail to open. |
| PBT-STORE-LIFECYCLE | [Store](../../../internal/core/store/README.md): 1–60 append/batch/receipt/settle/rollback/reopen actions, three scopes/consumers | Independent fact/acknowledgement model; effect idempotency, rollback isolation, pending/history and durable work |
| PBT-CODEX-TERMINAL | [Codex](../../../internal/plugins/harness/codex/README.md#property-boundary-pbt-codex-terminal) with generated execution histories and command output containing NUL | Durable state decodes after each step. Command details preserve text and exit status, the first terminal outcome persists and each rejected follow-up retains its notice. |
| PBT-OPENCODE-PERMISSION-REVIEW | [Permission review](../../../internal/plugins/harness/opencode/README.md#permission-and-account-boundaries). Vary root/child asks, mode, duplicate deliveries, classifier outcomes and manual or lifecycle changes before completion. | A delayed review can issue at most one matching native reply. Errors and stale results leave authority with the user. The controlled reviewer exercises races independently of model judgment. |
| PBT-OPENCODE-QUOTA | [Account binding](../../../internal/plugins/harness/opencode/README.md#permission-and-account-boundaries). Empty settings, generated non-Go defaults, native credential switches, late Go or Zen replies, logout, binding faults and failed or missing Go meters with API keys or OAuth | The contributor preserves the account's reported percentage and window ID across model choices, withholds the prior account immediately on a SQLite credential revision and accepts only the current Go and Zen readings. A local Go ledger read or write failure preserves the verified Zen balance. Scripted native RPC and remote HTTP isolate route and lease faults that a single live account cannot reproduce. |
| PBT-OPENCODE-ZEN-BILLING | [Zen account binding](../../../internal/plugins/harness/opencode/README.md#permission-and-account-boundaries). Generate Zen-only or mixed rosters, decimal prepaid amounts including zero, alternate ledgers, wrong workspaces, OAuth lease and route changes, expiry between workspace verification and billing, key-only bindings and billing failures | The real read pipeline publishes the exact USD balance only for the verified workspace's prepaid ledger. Go windows have independent availability. Scripted peers exercise account misbinding, cross-origin redirects and misleading response fields without using live credentials or changing workspace billing. |
| PBT-MOKU-MESSAGE-TELEMETRY | [Message context](../../../internal/services/moku/README.md#context). Generate account changes and logout between messages with the periodic context already collected | Each outgoing context contains exactly the current message-scoped contribution. A periodic refresh cannot leave a duplicate stale account block. |
| PBT-MOKU-LEDGER-CYCLES | [Usage ledger](../../../internal/services/moku/README.md#usage-ledger). Generate two to four cycles, two account keys, reset readings, event times at cycle edges, and immediate or delayed deliveries. | Read the real file ledger after reopen and same-ID retries. Each cycle retains its provider reading, all eligible tokens and only the matching account's cost. |
| PBT-AA-VERSION | [AA evaluation context](../../../internal/plugins/contexts/artificialanalysis/README.md). Independently generate roster, release, configuration and historical version labels, including missing and conflicting detail declarations. | Exact per-row attribution through mixed-version caches, conditional 304, restart and compact routing. The generated combinations cover stale or incomplete version evidence unavailable from one live capture. |
| PBT-CODEX-CATALOG | [Codex](../../../internal/plugins/harness/codex/README.md): client version, valid/malformed timestamp and a write before/during/after acquisition | Counted native probes distinguish reuse, one re-enumeration and reuse of the new result |
| PBT-CODEX-CATALOG-CONTENT | [Codex](../../../internal/plugins/harness/codex/README.md): Native cache writes that change timestamps, metadata, model IDs, model capabilities or writer version | For a compatible cache the fingerprint compares the model payload independently of its surrounding metadata |
| PBT-CODEX-CATALOG-READERS | [Codex](../../../internal/plugins/harness/codex/README.md): A strict caller acquires a cold, warm or in-flight catalog while the native source settles or continues to change | Only settled native facts can be returned and retries stop after two changing observations |
| PBT-CODEX-SETTINGS-OBSERVATION | [Codex](../../../internal/plugins/harness/codex/README.md): Thread resolution, permission edit, initial capture or pinned validation with optional auto-review and partial native facts | With a stable source a decision requests zero or one strict observation and propagates errors for its required facts |
| PBT-CODEX-WORKSPACE-POLICY | [Codex workspace policy](../../../internal/plugins/harness/codex/README.md). Generate configured roots and network access across successive extra and empty grants. | Each turn payload retains native settings and drops previous extra roots when a new turn has no grant. This covers the adapter wire boundary independently of Git ownership checks. |
| PBT-CODEX-TIER | [Codex import](../../../internal/plugins/harness/codex/README.md#settings-tools-and-execution). Vary model-specific tier IDs, their order, native configuration and retained choices with overlapping display names. | Imported Fast pins a supported catalog ID. Explicit choices round-trip and unsupported tiers fail even when another model advertises them. |
| PBT-OPENCODE-ROUTING-RECOVERY | [OpenCode discovery](../../../internal/plugins/harness/opencode/README.md). Generate a committed or rolled-back account switch, zero to two changes during acquisition and one 502, 503 or 504 from the native model GET. | Two SQLite connections exercise real lock contention with a scripted native model service. The routing entry returns only a complete catalog for the settled source, preserves the prior identity on rollback, honors caller timeout and stops after a second source change. |
| PBT-OPENCODE-EXECUTION-CATALOG | [OpenCode settings](../../../internal/plugins/harness/opencode/README.md). Permute native directory success, a paid route with missing credentials and a native read error for a retained Flash/max profile. | The execution editor receives settled model choices or a diagnostic. A retry can recover access. Scripted native replies exercise account exclusion and recovery without changing account credentials. |
| PBT-CODEX-REVIEWER | [Codex](../../../internal/plugins/harness/codex/README.md): native CLI versions around the support threshold, reviewer fields and generated managed reviewer lists or read failures | An unset native override gives the same capability as a recognized reviewer. Exclusions and unreadable requirements still block auto-review. Generated replies exercise managed policy combinations without changing the host's permissions. |
| PBT-REPORT-PREVIEW | [Report](../../../internal/plugins/applications/report/README.md): Go fuzz over bounded arbitrary HTML | Parser safety and preview code-point bound |
| PBT-TIMELINE-FOLLOW | Vary an overflowing viewport, top inset, bottom overshoot and backward travel in quarter points. [Reader contract](../../../app/macos/Sources/Shared/PluginUI/README.md#reading-and-execution-disclosure) | The production follow decision survives recoil, releases on travel into history, holds at a stationary reading position and resumes on approach within 1 pt or on crossing the end. Fractional distances exercise reversals a window replay samples only at its display scale. |
| PBT-OVERVIEW-GEOMETRY | [Overview](../../../app/macos/Sources/Host/Overview/README.md#property-boundaries): 0–18 cards, generated footprints and viewports with a height-limited projection | Top and bottom margins are 30pt each when the window is taller than 60pt and zero otherwise. Framing is invariant under independent tag filter and Chief Bar heights. Single rows at natural and half scale check the exact horizontal fit threshold and both scroll endpoints. Independent geometry constraints, regular-grid lower bound and exact area/fit of shuffled six-tile rectangles. Mixed five-card scenes vary width and span. Occupied cells expose any interior row gap that fits a single-row card below |
| PBT-OVERVIEW-COLLECTION | [Collection budget](../../../app/macos/Sources/Host/Overview/README.md#property-boundaries), 0–12 mixed-span ordinary cards and 1–2 types of 0–10 ranked reports in shuffled product order | At fractional viewport boundaries, score legal prefixes by production scroll distance and then member count. Before viewport admission, only default idle groups apply. Generated visits check length-adjusted foreground dwell, pauses, 30-minute aging and the 24-hour window for repeated short visits. |
| PBT-COLLECTION-REGROUP | [Member panel lifecycle](../../../app/macos/Sources/Host/Overview/README.md#property-boundaries), 9–12 Reports, 1–2 panels with 1–3 visits of 1–7 seconds each | Compare live group order before and after Back, at Close and after dismissal. Check saved reading evidence independently, including repeated short reads. |
| PBT-HARNESS-SETTINGS | [Settings](../../../app/macos/Sources/Host/Settings/README.md#mounted-harness-settings-property). Open a fresh, saved or Alpha profile. Permute discovery and visits across Codex, Claude, Pi and OpenCode, edit models and efforts or variants, optionally hold a cold publication, fail and retry detection or catalog reads, or race an overlapping save. | Mounted controls, draft and closed-page notices agree with complete choices. Check SQLite before close, after save/retry and on reopening. Scripted native replies expose orderings that one installed roster cannot reproduce. Failed refreshes retain the last published options. |
| PBT-OVERVIEW-STATE | [Overview](../../../app/macos/Sources/Host/Overview/README.md#property-boundaries): generated clearances, sparse and crowded starts, horizontal scroll, 18 event attempts plus reduced corpus | Mounted membership, scale, vertical containment and clamped horizontal position. Clearing the bars preserves geometry and the solve count. |
| PBT-SYSTEM-COMBINATION | [Runtime](../../../internal/core/runtime/README.md#property-boundaries) with 1–3 scopes, role-wise HTTP/SSE faults, action sequence and restart | Real Codex, composition and loopback provider. A stalled read opens a function call and withholds its completion until the client disconnects. The peer checks that one fresh snapshot supplies the completed source answer and Chief receives it. The durable transcript must contain one completed history question per child, including the child whose lookup retried. The Talk oracle checks the durable transcript across restart because the catalog preview can evict earlier replies. Checks also cover the current read request’s tool declarations, ordered tool results for finished, missing and repeated stop targets, user Stop provenance in the Chief model request on generated interrupt actions, visibility immediately after each Report archive or restore, scoped effects and retained facts. |

The limited cross-boundary properties have distinct value: Codex's absorbing
terminal state supplies Runtime execution facts. Codex cache writes can occur
during enumeration and leave a fallback model list apparently fresh. Report parses untrusted agent
output; geometry has mathematical invariants. Collection membership has a finite set of legal prefixes with an independent scoring rule. Deferred regrouping spans multiple visits with different promotion times inside a single panel. Mounted Overview state has a
latest-wins convergence contract. They do not justify expanding PBT to every UI
or plugin. The optional system property validates durable composition effects,
not user gestures. Power-loss recovery, all-Harness equivalence, live model
services, arbitrary concurrent clients and physical process crash recovery are
outside this inventory.

## Commands and budgets

From the repository root:

```sh
make pbt-go
make pbt-native
make pbt-native-state
CHIEF_SYSTEM_CODEX=/absolute/path/to/native/codex make pbt-system
make pbt-go PBT_ARGS='--seed 20261117 --cases 300'
python3 tools/verification/pbt/run.py --property PBT-MOKU-QUEUE --race --cases 300
python3 tools/verification/pbt/run.py --list
```

`make pbt` and `make check` use routine Go properties, native timeline follow, geometry, the collection budget and deferred regrouping.
Mounted state and system properties are opt-in. Run Swift builds/properties
serially. The system suite requires macOS, a native executable (not the npm
JavaScript launcher), `sandbox-exec` and loopback listeners. It uses isolated
profiles/configuration and a scripted model provider; it does not read user
conversations or contact a real model service.

Rapid defaults to seed 1 and 100 cases per property. Stream storage runs 30 cases, worktree removal runs 5 and the system property runs 3. Swift timeline follow, geometry and collection budgets
default to 480 seeds, deferred regrouping to 64, mounted Overview and Harness settings to 8 each plus corpus. `--cases` (1–10000),
`--seed` (nonzero UInt64), `CHIEF_PBT_CASES` and `CHIEF_PBT_SEED` control
generated budgets. `--timeout` defaults to 600s per property including compilation;
`--shrink-seconds` defaults to 30. Swift checks its shrinking deadline between
replays; one in-progress replay may finish afterward. Rapid has its own shrinking
bound plus Go's process timeout. The system scenario bounds execution at 90s,
with separate bounded native discovery/cleanup.

Report uses Go's native fuzz engine, 10s by default (`--fuzz-seconds`) and two
workers. Go exposes no deterministic mutation seed: replay the concrete corpus
input. A fixed corpus-only run is not the fuzz gate. `--cases`/`--seed` do not
control this engine.

`--go` selects the Go executable/wrapper (`scripts/go.sh` on macOS, `go` elsewhere).
`--swift-scratch` selects independent Swift build storage. On an offline machine
with all pinned dependencies cached there, `--swift-skip-update` uses resolved
versions without updating remotes; missing dependencies still fail. These options
do not modify global toolchain or package configuration.

## Replay and evidence

```sh
python3 tools/verification/pbt/run.py --property PBT-RUNTIME-ADMISSION --seed 20261117
python3 tools/verification/pbt/run.py --property PBT-RUNTIME-ADMISSION --failfile /absolute/counterexample.fail
python3 tools/verification/pbt/run.py --property PBT-OVERVIEW-STATE --replay /absolute/reduced.json
./scripts/go.sh test ./internal/plugins/applications/report -run FuzzReportHTMLProjections/CORPUS_HASH -count=1
```

The mounted settings property requires a macOS graphical session and the pinned
Go toolchain. It builds the settings peer in a temporary directory and creates
a new profile per trace and shrink attempt. Its [JSON corpus](settingspeer/testdata)
supports individual replay.
The OpenCode single-variant replay switches from a model with a selected named
variant to one with only the base variant. It verifies the mounted
**Default configuration** label and saves without selecting a variant.
It checks the persisted and reopened value against the
[OpenCode settings contract](../../../internal/plugins/harness/opencode/README.md).

```sh
python3 tools/verification/pbt/run.py --property PBT-HARNESS-SETTINGS --seed 20261125 --cases 24
python3 tools/verification/pbt/run.py --property PBT-HARNESS-SETTINGS --replay tools/verification/pbt/settingspeer/testdata/alpha-reasoning.json
python3 tools/verification/pbt/run.py --property PBT-HARNESS-SETTINGS --replay tools/verification/pbt/settingspeer/testdata/opencode-single-variant.json
```

Rapid replays package `testdata/rapid` corpus before generated cases; ignored or
invalid corpus inputs make the runner exit 2. Explicit `--failfile` input is
snapshotted and hashed, decoded using Rapid v1.3.0's v0.4.8 format and executed
through `rapid.MakeFuzz` in a separate `explicit-replay` subtest. A completed pass
must be observed before generated checks run; malformed/version-mismatched or
out-of-domain input exits 2, a reproduced assertion exits 1. The summary records
the input identity and replay result separately from random counts. The
[test-only adapter](rapidcheck/check.go) is shared by all Rapid properties; it
does not enter product binaries. Failure emits a seed and minimized `.fail`.
Swift failures name the seed and input, save
`original.json` before shrinking, then `reduced.json`. Swift JSON replay executes
only that input and labels it as replay. Go fuzz writes failures to
`testdata/fuzz/FuzzReportHTMLProjections` with the concrete replay command.

Each invocation prints a new evidence directory, or accepts `--artifacts` naming
a directory that does not yet exist. `summary.json` records HEAD, dirty status,
tracked patch/untracked hashes, platform, commands, seed, budgets, elapsed time
and child exit codes. Each property has `output.log` and retained corpus; system
failures additionally retain provider/fault/convergence evidence and print
isolated profile paths. Evidence is diagnostic output, not production logging.
No production logging API is required. Business history, transcript and execution
results remain part of the property oracles.

Runner exits: `0` completed selected properties; `1` execution/assertion or missing
execution witness; `2` invalid configuration, missing declared capability, tool
launch/evidence error; `124` outer deadline; `130` interruption. Exact child exit
codes remain in the summary. Missing capability, skips, empty filters and timeouts
are never passes. Partial runs list only executed properties and cannot be
reported as a completed suite.

[Routine CI](../../../scripts/ci/README.md) runs the Go and headless native properties and uploads evidence.
Source/build success alone does not establish coverage. Record actual results
with the tested commit in the delivery record.

`python3 tools/verification/pbt/verify.py --output /tmp/replay-cli-evidence`
replays six generated inputs with malformed headers, unsupported versions or
invalid words, plus one valid header with its input exhausted. It runs the
Runtime admission corpus with a temporary Go overlay that injects an oracle
failure, then replays the same corpus without the overlay to witness the pass
and the three generated cases that follow. This CLI e2e verifies replay plumbing; it does not
add a Runtime property or ordinary example tests, nor certify every counterexample.
