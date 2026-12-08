# Development diagnostics

The macOS application and bundled Go Runtime emit local operational events to
the macOS unified log. Bundled diagnostics require the development bundle identifier
`com.mokusei.native.dev` and the bundled
`Contents/Resources/build-provenance.json` channel `development`. The Runtime
checks the enclosing bundle of its resolved executable. Build configuration
and environment variables do not select bundled logging. The development tool also
marks its standalone `.build/go/chief-runtime` for the WAL counters below.
Other standalone executables and the production, Alpha and demo bundles leave
this subsystem quiet. A
development client can still connect to an existing Runtime started elsewhere.
Events then reflect each process's own bundle.

```sh
/usr/bin/log stream --style compact --predicate 'subsystem == "com.mokusei.native.dev.diagnostics"'
/usr/bin/log show --last 30m --style compact --predicate 'subsystem == "com.mokusei.native.dev.diagnostics"'
```

The `native` and `runtime` categories share the same event format
`operation phase trace=<digest>`. To follow one operation, filter for its
`trace=` value. A renderer command, content subscription or voice attempt
can carry a fresh random UUID over authenticated loopback. The logger uses a
96-bit SHA-256 digest of that UUID. Runtime-only operations can generate an
independent trace. Background, recovery and UI boundaries without a shared
operation can have an empty trace or start a fresh one. Trace identity is
independent of command receipts, execution IDs and application state.

Events contain code-owned labels, with no error descriptions, command arguments,
user or model text, audio, URLs, filenames, filesystem paths, account metadata,
credentials or native tool output. The two backends write to the OS log,
where macOS controls access and retention. Business records, response envelopes
and startup-error files keep their own semantics. The diagnostic stream is
best-effort and does not establish audit completeness or performance results.
Per-frame, per-token, routine content-delta and successful polling events are
outside the instrumentation. Successful store commits contribute to bounded WAL summaries.

## Local incident attribution

Build the development bundle with `make dev ARGS='--no-open'`. The next
launch of that bundle enables the native instrumentation. WAL accounting
starts when the instrumented Runtime opens its SQLite store. A development
client can attach to a previously running Runtime, so inspect both processes
when recording an incident.

Run the [incident reader](../../../tools/diagnostics/incidents.py) from the
repository root. The first command selects recent activity. The second takes
the time interval, Runtime PID and executable UUID from a macOS disk writes
report. Supply the path to one report from `/Library/Logs/DiagnosticReports`.

```sh
python3 tools/diagnostics/incidents.py --last 1h
python3 tools/diagnostics/incidents.py --disk-report /path/to/chief-runtime.diag
```

For a known GUI process use `--pid PID --start 'YYYY-MM-DD HH:MM:SS'
--end 'YYYY-MM-DD HH:MM:SS'`. Local timestamps use the Mac's time zone.
Pass `--archive /path/to/capture.logarchive` to query a saved macOS log
archive, or `--input capture.ndjson` to analyze an existing `log show
--style ndjson` export. Retain `activityCreateEvent` rows and backtraces
for the selected GUI PID with `--info --debug` when exporting. The live
reader fetches the required parent activity records itself.

**SQLite writes.** The `wal` section ranks sources by measured WAL page
payload and retains the source sites and counters in each window. A site
identifies compiled code in the observed build. A boundary flag means the
window also covers time outside the requested interval. Missing windows,
missing source rows and unknown transaction counters are evidence gaps.
An empty result means there are no retained measurements for that selection.
The OS dirty-volume value and the SQLite page counters use different
accounting. The open marker carries the compiled Runtime VCS revision and dirty
flag when the toolchain supplies them. A dirty flag requires an independently
retained binary or patch to reconstruct the exact source. Checkpoints can write the main database, and the process can
write other files. [Writer counters and accounting boundaries](../../core/store/README.md)

**Layout reentry.** Each row in `layout` corresponds to the exact SwiftUI
warning that a hosting view skipped a reentrant layout pass. A
`synchronousReceiver` match requires a receipt in the same process, boot,
image and thread, a matching OS activity or ancestor, and a backtrace frame
inside the instrumented method's call site in that binary. The receipt
identifies the receiving subtree and its window. The nearest known application
view and the bounded list of descendants describe the hierarchy at receipt time.
A skipped child can be one of several candidates. `activityOnly` preserves
a matched activity when the call-site frame is absent. `unattributed`
means the retained evidence cannot identify the receiver. Recent input
is context and does not establish causation.

## Module boundaries

Depth here means that callers can accomplish something through a small
contract while the owner hides materially more policy or state. The
[Go import checker](../../tooling/architecture/check.go) and
[Swift package graph](../../../app/macos/Package.swift) describe dependency
boundaries. Depth is judged at the named operation and can vary inside a
package.

| Boundary | Interface and complexity it owns | Diagnostic events |
| --- | --- | --- |
| [Daemon and profile](../daemon/service.go) · [Profile](../profile/profile.go) | `Serve` and `Acquire` own canonical-profile exclusivity, launch and publication ordering, cooperative revocation and joined cleanup. | Ownership failure, bootstrap, ready, drain and exit. |
| [Transport](../transport/server.go) · [Command execution](../transport/executor.go) · [Receipt lookup](../transport/receipt_query.go) · [Content](../transport/content.go) | Invoking a channel hides HTTP admission, detached durable write execution, deduplication and outcome lookup. Content subscriptions hide revisioned publication and bounded delivery. Depends on the host port and profile. | Known command receipt, admission rejection, actual invocation and response outcome, traced receipt lookups and terminal content publication failures, including backpressure and size limits. |
| [Store](../../core/store/store.go) · [SQLite commit](../../core/store/sqlite.go) · [Lifecycle index](../../core/store/lifecycle_index.go) | `Update` and `Snapshot` hide serialized durable commits, immutable published snapshots and lifecycle indexing. System SQLite is the persistence dependency. | Lifecycle validation and SQLite commit failures. |
| [Runtime](../../core/runtime/threads.go) · [Projection](../../core/runtime/publisher_incremental.go) · [Settings](../../core/runtime/settings.go) | Command callers receive execution admission and public projections. Runtime owns concurrency fences, workspace and attachment ownership, execution acknowledgements, settings CAS and incremental projection. Its operating contract spans multiple capabilities. | Send admission/native dispatch, missing acknowledgements, projection failures, settings transitions and semantic-tag changes. |
| [Chief coordinator](../../services/moku/coordinator.go) · [Thread search](../../services/threadsearch/grep.go) | `Submit` hides serialized Chief ownership, resolved context, configuration admission and native handoff. `Grep` hides bounded retrieval across authoritative Harness text. | Chief input admission and context failure, and a retrieval outcome. |
| [Harness port](../../core/plugin/harness.go) · [Codex](../../plugins/harness/codex/adapter.go) · [Claude](../../plugins/harness/claude/harness.go) · [Pi](../../plugins/harness/pi/adapter.go) · [OpenCode](../../plugins/harness/opencode/thread.go) · [Antigravity](../../plugins/harness/agy/thread.go) | The common `Open` and `Handle.Send` operations hide five native protocols, state translation, process ownership and recovery. Native engines own their provider authentication, models and execution. | Dispatch attempts identify the built-in Harness. Follow-up deferral, successor reservation and failed native sends share the admission trace. |
| [Workspaces](../../services/workspaces/manager.go) · [Attachments](../../services/attachments/repository.go) · [Dispatch configuration](../../services/dispatchconfig/configuration.go) | Prepare or retain calls hide Git worktree proofs/rollback, attachment staging/ownership and versioned provider acquisition. Dependencies are Git, the profile filesystem and Store respectively. | Worktree validation/rollback, file staging/retention and publication/fallback. |
| [Application Host](../../hosts/applicationhost/operations.go) · [Background Runner](../../plugins/applications/background/runner.go) · [Report](../../plugins/applications/report/domain.go) · [Tag](../../core/runtime/tags.go) · [Git](../../plugins/applications/git/monitor.go) | Domain commands and background behaviors hide scoped capability checks, transaction receipts, batch recovery, references or tag effects. Git owns bounded external process reconciliation. | Traced domain commands, batch attempts and their persisted retry or settlement outcomes, Tag mutation, and Git polling failure transitions. |
| [Context Host](../../hosts/contexthost/collect.go) · [Artificial Analysis](../../plugins/contexts/artificialanalysis/source.go) · [Discovery](../discovery/cache.go) | Collection and cache reads hide contribution policy, timeout/fallback, bounded coalescing and stale publications. Artificial Analysis is an external evaluation data source. | Collection/fallback, traced acquisition and actual discovery results under `discovery.probe.<harness>.<settings|routing|role>`. |
| [ChiefCore client](../../../app/macos/Sources/Core/RuntimeClient.swift) · [Composer](../../../app/macos/Sources/Shared/PluginUI/Composer/NativeComposerDraft.swift) · [Settings](../../../app/macos/Sources/Host/Settings/NativeSettingsDraft.swift) · [Onboarding](../../../app/macos/Sources/Host/Onboarding/NativeOnboardingState.swift) | The app owns profile connection, offline reconciliation, durable draft handoff, save conflict/rebase and first-run admission. Calls cross to Go through authenticated local transport. | Connection and command settlement, reading subscription recovery, draft handling, save and setup transitions. |
| [Overview](../../../app/macos/Sources/Host/Overview/NativeOverviewCanvas.swift) · [Reader](../../../app/macos/Sources/Host/HarnessHost/NativeHarnessThreadSurface.swift) · [Report](../../../app/macos/Sources/Plugins/Applications/Report/NativeReportApplication.swift) · [Browser](../../../app/macos/Sources/Plugins/Sidecards/Browser/BrowserWebSession.swift) | Native layout, reader resources and WebKit navigation each hide state ownership beyond their initiating action. Harness reader plugins translate their own state into the shared UI. | Scene geometry admission/errors, reader binding and subscription failure, Report reference failures, browser navigation outcomes. |
| [ChiefVoice](../../../app/macos/Sources/Voice/GlobalVoiceSession.swift) · [Codex voice relay](../../plugins/harness/codex/voice/relay.go) | Start, stop and mute hide permission, media leases, signaling and native V3 session handling. LiveKit WebRTC and the native Codex service sit at the media/provider boundary. | Call/media transitions, relay admission, skipped stalled transcription, handoff admission and destination failure. |

Public DTOs, [plugin declarations](../../core/plugin/application.go),
[static registration](../../../app/macos/Sources/Composition/NativePlugins.swift)
and presentation leaf views are thinner boundaries. The workspace shell and
the plugin UI target aggregate several distinct boundaries. Their routing and
rendering contracts expose more detail to callers than the narrower
`RuntimeClient`, composer and storage operations. Shared UI algorithms
such as the [Overview packing solver](../../../app/macos/Sources/Host/Overview/NativeOverviewLayout.swift)
or the [Markdown parser](../../../app/macos/Sources/Shared/PluginUI/Reading/NativeMarkdownParser.swift)
can be deep in isolation, with diagnostics at their owning interaction boundary.
[Build and signing](../../../app/macos/build/README.md),
[architecture validation](../../tooling/architecture/check.go) and
[benchmark judgment](../../../tools/benchmarks/gate/README.md) have substantive
complexity in their own interfaces. They run outside the packaged application
and retain their own CLI and evidence outputs.

The platform's [bounded process runner](../processgroup/run.go) and
[work pool](../workpool/pool.go) are deep at their own operation boundaries
because they own cancellation, cleanup and resource limits. Diagnostic ownership
sits with the features that call them and can distinguish a user operation
from recurring maintenance.

## Following a failure

For a launch that times out before the window is ready, filter for
`workspace.startup` in the native category. The startup trace covers profile
admission, workspace preparation and writing the launcher's one-shot PID
receipt. The [workspace lifecycle](../../../app/macos/README.md) defines each
stage. For a rejected Runtime command, filter for the request's `trace=`
digest. A `received` event followed by `invalid_request` or
`request_too_large` without `invoking` locates the rejection before the Host
ran the command.

For a blank or stalled reading surface, start with `runtime.content` in the
native category. Filter on its trace digest to follow the resubscription
attempts and the Runtime's content publication errors. Reusing a live
subscription keeps its trace. The [content client](../../../app/macos/Sources/Core/README.md)
lists the timeout, recovery and terminal phases.

An exit can involve two native processes. The workspace reports failures under
`workspace.quit`. The cleanup helper uses `workspace.exit_helper` and its own
process ID and trace. Filter both operations when inspecting a quit.

```sh
/usr/bin/log show --last 15m --style compact --predicate 'subsystem == "com.mokusei.native.dev.diagnostics" AND (eventMessage BEGINSWITH "workspace.quit " OR eventMessage BEGINSWITH "workspace.exit_helper ")'
```

Discovery probes report source turnover as `source_changed`, an incomplete
native Codex inventory as `incomplete_catalog` and a native cleanup error as
`cleanup_failed`. Other outcomes use the standard completion, timeout,
cancellation and failure phases. The same request trace can show a source
change followed by a successful retry. Failed probes without an originating
trace receive an independent digest.

## Local verification

Run the [command and exit diagnostics replay](../../../tools/e2e/README.md#development-command-diagnostics)
on macOS to exercise the packaged Runtime, its standalone control and the native cleanup helper. A separate headless
check can use an isolated Runtime profile and a Swift client linked against
ChiefCore. Match native and Runtime trace digests for a request and verify
that the log contains only the documented event fields. Check channel gating
with a production identity, a mismatched channel and a standalone executable.
