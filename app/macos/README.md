# Native macOS application package

[Package.swift](Package.swift) builds the macOS application and its Swift modules. SwiftUI presents shared UI/state, with AppKit handling native text, input and window behavior.

App-owned viewports use the
[trackless scrollbar policy](Sources/Shared/PluginUI/README.md#scrollbars);
Report HTML uses thin, trackless WebKit scrollbars. External Browser pages and
embedded external frames retain their own styles.
AppKit controls retain scrolling, drag tracking and accessibility; transient
hiding follows system preferences. AppKit-owned viewports reserve a persistent
native gutter; SwiftUI-owned viewports retain SwiftUI's indicator visibility and
gutter measurement, with a persistent knob whenever scrolling is possible.

| Location | Responsibility |
| --- | --- |
| Sources/App | Mac application entry, windows and application lifecycle |
| [Sources/Composition](Sources/Composition/NativePlugins.swift) | Shared static Harness, Application and Sidecard registration |
| [Sources/Core](Sources/Core/README.md) | Protocol, connections, public state, host files and offline recovery |
| [Sources/Voice](Sources/Voice/README.md) | Workspace-level Codex voice session, microphone and WebRTC lifecycle |
| [Sources/Host/Overview](Sources/Host/Overview/README.md) | Layout, camera, selection and filtering |
| [Sources/Host/MokuScene](Sources/Host/MokuScene/README.md) | Chief Dock, Talk, dispatch and notes |
| [Sources/Host/Onboarding](Sources/Host/Onboarding/README.md) | First-run admission, role configuration and handoff into the Chief Dock |
| [Sources/Host/Settings](Sources/Host/Settings/README.md) | Settings drafts, validation and autosave |
| [Sources/Host/WindowNavigation](Sources/Host/WindowNavigation/README.md) | Window controls and reading navigation |
| [Sources/Host/Interaction](Sources/Host/Interaction/README.md) | Typed workspace actions and observable state for script-driven interaction |
| [Sources/Host/Git](Sources/Host/Git/README.md) | Built-in worktree facts and card extensions |
| [Sources/Shared/PluginAPI](Sources/Shared/PluginAPI/README.md) | Public presentation/capability contracts |
| [Sources/Shared/PluginUI](Sources/Shared/PluginUI/README.md) | Reading, forms, composer, cards and design resources |
| [Sources/Plugins/Harnesses](Sources/Plugins/Harnesses) | Codex, Claude Code, Pi Agent, OpenCode and Antigravity decode their projections into the [shared Thread reader](Sources/Shared/PluginUI/README.md#harness-transcript). |
| Sources/Plugins/Applications | Report and Tag native contributions |
| [Sources/Plugins/Sidecards](Sources/Plugins/Sidecards/README.md) | Conversation and browser |

## Development hosting-layout diagnostics

At workspace launch, a packaged `com.mokusei.native.dev` app with development
provenance observes the public AppKit `updateConstraintsForSubtreeIfNeeded`
entry point on the main thread. The [observer](Sources/LayoutDiagnostics/ChiefLayoutDiagnostics.m)
calls the existing implementation once inside an OS activity. Other bundle IDs
and channels keep the original method. The observer does not request layout.

A `layout.constraints scope` notice in the development diagnostics subsystem
identifies a process-local receiver, window number, receiver class and nearest
Chief view class. Its candidate paths start at `0` (the receiver) and append
zero-based child indices. They describe Chief views and hosting views present
when the scope was recorded. Traversal is limited to six levels, 64 nodes and
eight labels. `truncated=1` marks an incomplete list. Recent input records only
the class of the current event if it belongs to this window and is at most two
seconds old. It does not establish what initiated the fault.

A live receiver reuses its scope for up to 60 seconds. A parent, window or
input-class change obtains a fresh scope, as does a backward clock step. The
scope is released with the view. The [incident collector](../../tools/diagnostics/incidents.py)
joins the actual SwiftUI warning to its scope using OS activity records. It
also checks that the fault stack contains the mapped image UUID and code
range of the synchronous AppKit call. A matching receiver identifies the
public subtree being queried. Candidate paths may have changed since the
scope was recorded. Missing scope records, activity ancestry or stack frames
limit attribution. The observer does not cover framework paths that bypass
this public entry point.

If several hosting views are candidates, an arm64 development session with
matching debug symbols can capture the live view during a controlled visit.
Attach Xcode's LLDB to the intended debuggable Chief development process,
then load the [one-shot capture](../../tools/diagnostics/layout_debugger.py)
from the repository. Replace the path with the absolute checkout path.

```text
(lldb) command script import /path/to/Chief/tools/diagnostics/layout_debugger.py
(lldb) chief-layout-capture
(lldb) continue
```

The breakpoint stops at the SwiftUI warning only when its caller is the
hosting reentry check. During that stop, the command reads the receiver
argument of the active Chief constraints call, compares the Swift self
register in both system frames, and checks for that exact live hosting
view in the receiver's public AppKit subtree. `matchedLiveHost` reports
the child-index path at the fault. `unavailable` means the symbol, frame,
register or bounded traversal could not verify an instance. The command
disables its breakpoint at the first matching warning. Use `continue` to
resume the app. Other architectures, operating-system symbol changes and
targets without debugger access limit this optional capture.

## Local file links

The Agent, Execution and related-execution Markdown readers share the
[workspace link service](Sources/Host/Shell/NativeWorkspaceServices.swift).
Applicable web and HTML links can be claimed by the Browser sidecard before
system handoff. The [local file handler](Sources/Host/Shell/NativeLocalFileLink.swift)
checks access, preserves file URL queries and fragments for the system open,
and awaits the default app handoff without Launch Services error dialogs.
System HTML opens still require an admitted local HTML document. Missing paths,
denied access and unsupported filesystem objects have separate notices.

After a failed app handoff the host rechecks the path and asks Finder to select
the original item. Finder can then preview supported files with Quick Look.
A Finder reveal locates the item. [Native replay](../../tools/e2e/README.md#local-file-links)

## Read-only demo workspace

`make pack ARGS='--channel demo'` builds the signed native `app/macos/dist/Chief Demo.app`.
Finder launches it directly into the demo. Its separate bundle identifier,
`com.mokusei.desktop.demo`, selects the same SwiftUI App as `Chief --demo` before normal launch options, profile admission,
factory-reset recovery or exit cleanup. All other workspace flags are inert on that path.
Help → Open Demo Workspace requests a new instance of the same app bundle with this argument.
The demo uses the production window style, dimensions, traffic lights and full-content surface.
The Overview leaves the space between cards transparent so the window material can sample the desktop.
Demo keeps its General settings in memory. Full-screen wallpaper starts off and can be enabled for the current demo visit. [Window backdrop](Sources/Host/WindowNavigation/README.md#window-and-reading-navigation).
Exit Demo is in the application menu (Command-Q). Closing the window also terminates that instance.
The demo owns its directory, per-directory tag and reader selection in memory and disables window restoration.

[Demo composition](Sources/Composition/Demo/) supplies synthetic Codex public observations,
materialized turns, per-worktree Git metadata and report catalog entries to the registered native plugins.
Checkout adapts address validation, receipt pricing and browser-check scenarios from the
collected Orca examples. API Platform adapts scoped access and usage notifications from the
Multica ship board. Launch Desk adapts onboarding, localization and support work from its launch and triage boards. Checkout has three reports covering receipt totals, wallet retries and partial refunds. API Platform and Launch Desk each have one report. Each report covers its own cited execution, and each folder also has nine standalone threads across four semantic tags. The catalog passes the production Overview column budget to both plugin projectors. A lone Git or Todo extension shares a two-column, one-row card with its thread identity. The executable contains the rewritten examples and local report HTML.
Sample paths are display values. The demo constructs no Runtime client, profile preferences,
automation server, provider discovery or Git service. Report reads resolve only fixture
documents and their cited executions. Agent commands and external navigation have no live implementation.
The Overview uses the production canvas, directory controls, semantic and status rails, and Dock clearances.
The same Moku scene and Dock own the bottom edge. Agent and Report readers open in the production reading panel stack.
The Agent sidecard workspace receives a materialized conversation and bound actions through its reading host.
Demo composer drafts and Settings edits live in memory. The Settings diagram reads a sample Codex installation and model catalog.
Opening a cited execution uses the same history reader and input target as a live Report. The Dock moves
to the execution column and opens its in-memory draft once the column settles. Returning to the related
list closes the input. Running plans are recorded states.
[Demo reader and draft replay](../../tools/e2e/README.md#demo-related-execution-draft)

To edit the boards, change the entries in [DemoBoards.swift](Sources/Composition/Demo/DemoBoards.swift).
Each entry supplies a topic, prompt and reply. Its optional Git observation, plan and report story
determine the card the plugins project. Folder and tag filters derive their membership from those same entries.
Run `make smoke ARGS='--channel demo'` after packaging to verify the bundle, its signature and resources without opening a window.

## Isolated benchmark launch

The explicit `--benchmark-scenario overview` launch requires an isolated
`--data-dir` and automation socket, completes onboarding before workspace creation
and disables scene restoration. `--benchmark-agent-emoji-badge flat|liquid-glass`
is accepted only in that scenario. It selects the 44pt Agent emoji backdrop.
Workspace and Demo use untinted Regular Liquid Glass for Agent and
Super Thread cards. The Agent emoji uses a separate Clear glass backdrop. The
benchmark uses the same card surface for both badge modes. Its public
`benchmark-scenario.json` receipt records PID, material and accessibility settings.
The [external comparison runner](../../tools/benchmarks/README.md#agent-emoji-badge-material-comparison)
uses only the built artifact and that protocol, without linking product modules.

Agent Thread detail displays assistant replies and execution records including reasoning,
tools/activities, approvals/questions, review, context compaction, background work,
execution status, author and usage. Errors are exempt from the content allowlist:
explicit error records, error-level notices, failed assistant messages and
execution failures remain readable, including after completion and with work
collapsed. When a Harness explicitly attributes an error to a recoverable
execution step, and that step sits before a later settled assistant reply with
displayable text in the same completed execution and user turn, the error is a
recovered diagnostic: it joins execution work and remains available when work is
expanded. Independent error notices, terminal failures and errors after the last
successful reply remain readable. Recovery also requires positive native
turn/order evidence from parent rows; confirmed child rows are excluded and keep
independent diagnostics. Truncated projections, locally captured steers, stale
native evidence and unproven merged history retain diagnostics. Inherited
read-only history has no reliable source
execution terminal state, so it keeps its diagnostics visible.
A manual follow-up appears immediately in the running execution’s reader. Its command ID joins the submitted message to its native chronological position.
They use a compact two-line surface with literal
text and the recorded message time, without an author/sequence heading or delivery
status. Long text and attachment/annotation details expand on demand; absent
message times stay absent. Initial user input, internal/developer/system input,
ordinary info/warning notices and plan timeline entries are excluded.
History headings and sidebar labels use the title
stored for their exact execution. Until it is available, they use that execution's
user instruction, falling back to its timestamp when the instruction is blank or unavailable.
Thread title/emoji remain catalog metadata; the current title is never used to
fill missing historical titles.

This is a native reader policy shared by Codex, Claude, Pi and OpenCode across
live, loaded historical, inherited/fork and deferred execution content (including
OpenCode child sessions). Chief's coordinator audit and Dock retain
their own projections. Adjacent execution entries stay grouped across hidden entries. Running/waiting
executions retain settled assistant replies. Unfinished assistant messages do
not display incrementally: each message renders its complete body only after
it settles, even if the execution continues. This also applies to the Execution
Sidecard.
After termination, intermediate ordinary replies belong to summary-only execution
work; only the last non-error reply, independent errors, pending interactions
and an explicitly targeted reply remain separate from summaries.
Failed tools remain execution work: hiding work hides their rows and diagnostics
as well. In both readers, showing work reveals the shared reasoning and tool
counts and the reported reasoning usage. Tool-group titles
(such as Used tools), Hooks, commands, reasoning bodies and failed-tool
diagnostics are execution details and never mount here; deferred detail content
is not acquired. This applies while running, streaming, waiting for an interaction
and after completion; pending permissions/questions remain actionable.
Background terminal/task sections expose only static counts
and status, without commands, task descriptions or disclosures; hiding work
hides those summaries too.
Failure status does not create another execution boundary or an independent
error message.
OpenCode child sessions retain independent assistant errors without revealing
their sibling tools, even when execution summaries are visible. Lightweight
Pi/OpenCode history retains interim
reply data for explicit message visits without loading execution detail; the
reader applies the same terminal-execution policy to live settlement, loaded
history and inherited turns. Repeated native tool references render
once by identity; separate calls with equal labels or output remain separate.
See the [reader contract](../../design/reading.md)
for the implemented policy and its verification limits.

Panel opening uses compositor-owned geometry. Ordinary Agent card readers start
hidden preparation after native animation-start delivery, overlapping travel;
content drawing, input, accessibility, text entrance and secondary surfaces wait
for arrival. Source-less and non-Agent entries keep their existing mounting gate.
Once submitted, panel travel is independent of main-actor animation ticks;
reader mounting can still occupy the main thread.
Data-only route prefetch overlaps content acquisition with travel; a bounded
short-lived cache transfers continuously subscribed ready data between readers.
Codex, Claude, Pi and OpenCode reader admission validates/decodes changed opaque state off the main actor,
reuses only exact immutable inputs. Claude, Pi and OpenCode keep the last prepared reader and row mounted during same-thread updates, publishing the matching input and decoded state together; changing threads starts a fresh admission. OpenCode groups messages by execution during admission; Codex skips construction of collapsed work rows.
Read-only transcript TextKit views disable Writing Tools. Reader/view, history
requests and scroll state remain scoped to their existing lifetimes. See the
[reading data contract](../../design/reading.md). Native
content and error admission policies remain owned by their existing boundaries.
See the [reading lifecycle](../../design/reading.md)
for ownership and admission boundaries.

The Report document viewport fades in with a 200ms Core Animation opacity track
after its first successful WebKit load in a reader visit. A body revision reloads the same WebKit view after the matching
HTML arrives. The displayed page stays visible during the read, and the related
sidecard keeps its selection and width. A failed read or load exposes Retry.
The Super Thread's selected associated execution uses a persistent composer
without suppressing its document or sidecards; covering surfaces such as Settings
still suppress them. The default document/list keeps Moku input closed and
rejects expansion through the capsule, Compose shortcut/menu and scripted actions.
Surface suppression belongs to the Report route rather than its send context,
which is revoked before the execution preference arrives.
See the [Report admission contract](../../design/overview.md).

Report related executions target a 3:7 sidecard-to-Report width in list state
and 5:5 in execution detail, subject to the shared width constraints and stacked
layout. The related list uses individual 16pt Liquid Glass items without
number prefixes or connector lines. Each item shows its source Thread's validated
generated emoji (📝 when absent), its exact execution title, a four-line agent
message excerpt, Harness identity, current Thread status and cited execution elapsed time
instead of token usage. Thread name, cited execution status and execution UUID
are omitted from the card body. Current status includes background work and
remains unknown when facts are unavailable; it updates through catalog
invalidation while the list is open. Binding-conflict warnings remain visible. A single
click queries `report.relations` again and opens the source Thread's latest
execution, including running executions, in the existing sidecard reader.
The card's title, excerpt and timing still describe the report's cited execution;
this navigation never rewrites report references or Thread bindings. The excerpt
uses the same Harness-owned message selector as the ordinary Overview card,
restricted to the cited execution: eligible live reasoning and complete assistant
messages refresh through existing catalog invalidation. Terminal compact history
can fall back to its own retained reply summary; active incomplete assistant text
and user-prompt fallbacks are excluded. The Host still excludes Moku and Moku
history, and OpenCode retains its main-session/inherited-message filters. No
conversation content lease, polling or additional catalog payload is introduced.
Missing, out-of-scope or execution-less Threads leave the list open with an unavailable
notice; query failures remain retryable by clicking again. Closing, covering or
replacing the sidecard invalidates pending navigation. Unknown timing is
explicit; absent eligible agent text leaves the excerpt empty. Reduced Transparency
uses opaque reading surfaces. Details use a floating Liquid Glass back button;
the list begins directly with its items. Trackpad edge pulls visit readable runs
within the selected Thread, then follow openable sources in card order at its ends. See the
[related-reader navigation contract](../../design/reading.md#report-and-execution-sidecards).
The Report prepares and retains the
current Markdown excerpts while its related sidecard is open, including during
execution detail. The list shows a loading indicator if those excerpts are still
preparing. A Core Animation opacity mask reveals the mounted list once, on its
first admission in the Report visit. Folded and
covered sidecards suspend excerpt work, and clocks only tick in the visible list.
Each selected execution waits for its scoped row and Markdown
parse readiness, then fades its entire native reader in once over 200ms. A visible
loading indicator covers preparation; hidden reader controls and accessibility
are excluded. Read errors and unavailable executions also admit readable content.
Later data updates and retries do not replay the entrance.
Sending from a referenced execution keeps Report open and updates that sidecard
in place. A successor execution enters through a downward reading scroll: the
old viewport moves up and the new one enters from below after content readiness.
The floating Back button still returns to the related list. Same-execution steer
keeps its reader and scroll position; historical forks use the accepted branch's
exact execution. See the [execution transition contract](../../design/reading.md).
When the related card changes width or folds, the retained Report HTML viewport
and shell share one interpolated size. Responsive content reflows during travel
instead of jumping to the destination width before the shell moves. See the
[Report viewport contract](../../design/reading.md).

New shared features register once through `NativePlugins.make()`. Platform-specific capabilities live behind their declared interfaces rather than a second copy of the page or plugin tree. [Build and packaging](build/README.md) describes Mac requirements and commands.

## System appearance and language

General’s interface theme controls the application’s AppKit appearance. Follow System
leaves the appearance inherited. Light and Dark set Aqua and Dark Aqua for this process.
Auxiliary windows and SwiftUI and WebKit reading surfaces inherit the
workspace appearance. Settings, the first-run panel, Chief Bar and Chief conversation use local dark chrome.

Chief uses the first language in macOS's global preferred-language list. Chinese
language identifiers, across scripts and regions, resolve to Simplified Chinese
(`zh-CN`). English and all other identifiers, including an absent preference,
resolve to English (`en-US`). The app resolves this before showing its first UI
and refreshes on system defaults and locale notifications and app activation.
Workspace surfaces and app commands use this language. The workspace publishes
the same locale to Runtime profile metadata before connection and execution
commands, and updates it when the language changes during a session.
The app bundle declares English and Simplified Chinese for system-owned menus
and panels. The Help menu opens the English product guide. While the startup surface waits for initial content, a
skillet tosses three agent marks over the workspace background in a 2.8-second loop.
Its bowl and handle span about 191 pt, matching the sleeping skillet on Overview.
The workspace opens as soon as the catalog is admitted. When it opens directly
on an empty status filter, the tossing agents settle and the same-sized pan
moves into place above the status title. Other destinations use their ordinary presentation. If
startup has a saved catalog, the mark stays up while Chief attempts the
initial connection. A failure allows browsing the saved catalog when available.
If no catalog is available, the startup screen identifies Chief's background
service and offers Reconnect. Provider discovery starts after the connection
succeeds.
Once the workspace admits a catalog, its routes and Overview filters stay
available for browsing during background synchronization and connection
recovery. Runtime availability still gates operations that require the live
service. Settings presents its own connection guidance where configuration
requires the service.

`desktop-preferences.json` stores the selected thread, last Overview space,
each directory's last tag (including an explicit Running choice), General preferences, onboarding and reading activity.
Each client applies its edit to the current file under the profile directory lock.
Report visits update the individual report record. [Desktop preferences](Sources/Core/README.md)

The profile's thread-reading directory also retains [recent Agent Thread visits](Sources/Host/Overview/README.md#recent-threads-at-empty-status-filters). Legacy nested appearance and language overrides are ignored. General stores its theme in the separate top-level `interfaceTheme` field. A preexisting profile still establishes prior use unless
the file explicitly marks onboarding as pending.

See the [system presentation replay](../../tools/e2e/README.md#system-appearance-and-language)
for the scenarios and their evidence boundaries.

Workspace startup and Dock presence are narrow observable facts. `hasSnapshot`
changes only when the workspace snapshot becomes present/absent, and the catalog
publishes `hasMoku` only when Moku is added or removed. `hasInitialContent` derives
from those two booleans, so payload updates do not invalidate startup/overview
ancestors and direct catalog installations retain the same presence semantics.
Offline and shutdown paths keep the last admitted snapshot as before.

The application, runtime-exit helper and Probe enter the shared
[native profile lease](Sources/Core/RuntimeProfileClientLease.swift) boundary
before retaining any profile-local state. Fresh rotation uses the same
cross-process admission and lifetime locks; offline preferences and drafts
therefore remain protected independently of the runtime service's ownership.

In the development bundle, `workspace.startup` records failures while reading
launch options, admitting the profile, recovering a pending reset or preparing
the workspace. A maintenance lock refusal during initial admission emits
`profile_maintenance`. Once the session has a model and presentation it emits
`workspace_prepared`. Launches requesting a PID receipt then emit
`receipt_written` or `receipt_failed` on the same trace. Runtime connection
and the launcher's three-second survival check finish independently.
[Development diagnostics](../../internal/platform/diagnostics/README.md)

Command-Q invokes the application menu’s Quit action in either keyboard mode. Quit remains available during Reload and never requires successful runtime cleanup. It gives local cleanup up to three seconds before requesting process exit; a second Quit skips pending application/drain waits while admitting the Runtime cleanup helper. The epoch-fenced exit helper continues cooperative service cleanup. Workspace teardown releases local clients even when service shutdown reports an error. Reopening waits for a retiring service and starts a fresh owner without clearing saved data.
Quit revokes the pending Reload's publication identity before cancelling it.
The retiring presentation's resource cleanup remains tracked until it drains;
its late completion cannot publish a replacement or clear a successor operation.
If Settings rejects Quit, a new operation joins that same retirement and restores
the workspace without discarding the unsaved Settings draft.
Once exit is accepted, ordinary exit admits the Runtime helper through atexit.
A separate 750ms background deadline forces exit if helper launch or exit handlers
block. A second Quit uses the same bounded exit path.

Development diagnostics group `workspace.quit` events on the app's exit trace.
`discovery_failed` marks a failed read of the owner's epoch.
`stop_failed` marks a failed workspace stop, `cleanup_deadline_reached` marks
expiry of the app's three-second Quit budget after Settings, and
`helper_launch_failed` means the app could not start its cleanup helper.
The helper runs under its own trace. Its terminal `workspace.exit_helper`
event distinguishes a profile lease failure or maintenance timeout
(`lease_failed`, `lease_timed_out`) from a cooperative stop failure or owner
wait timeout (`stop_failed`, `stop_timed_out`). Normal returns, including
finding no owner or preserving a replacement owner, are silent.

Before Runtime teardown, Quit flushes pending valid Settings edits. Invalid or
failed saves expose an explicit continue-editing or quit-without-saving choice.
The workspace lays out in window points. View menu zoom commands target focused
web content. Reload goes to the focused web content when available and otherwise
reloads the workspace.

Agent panels carry source title/emoji ink separately during deferred opening,
show a scoped skeleton while loading, and draw the full parsed Markdown body
once the reader is admitted. Completed turns keep their footer in the normal layout; running turns keep
their existing latest-message positioning.
In the workspace, opening an Overview Agent card carries its glass into the
reading panel and adds a soft violet tint. The card and reader share a 22 pt
continuous corner. See the [material and accessibility contract](../../design/reading.md#opening-and-return).
Closing to a visible card takes 420ms. Reader content fades over the first
80%, travel reaches the source card at 86%, and the shell crossfades to the
refreshed card over the final 14%. See the shared PluginUI and WindowNavigation
documentation for lifecycle boundaries and the current presentation contracts.

Super Thread cards with an authored cover occupy the shared 1×2 Overview footprint
(320×408pt). A passive 360×322 CSS-pixel logical HTML/CSS cover and the original metadata share one
glass surface. The cover sits 6pt inside its top and sides and extends into
the space above the title. The introduction is limited to three lines. The Report
plugin fetches `report.cover` by the independent catalog cover revision instead
of carrying HTML in the catalog. Its nonpersistent, input-transparent WebKit document
blocks author script execution, navigation and external resources. Closing/unmounting
cancels the card's load; cover failure leaves the native open/archive actions usable.
The Report plugin registration retains at most 16 cover documents/rendered images,
keyed by source, cover revision and appearance, within its workspace. Tag-scoped
collection remounts reuse those pixels while their new WebKit surface prepares;
no cached browser or persistent user data is involved. WebKit stays hidden until
its complete final-frame snapshot, and that image remains underneath it through native
layer commits. Revision/theme changes use a fresh entry. See the
[cover presentation contract](../../design/overview.md).
The generation tool describes the cover's dimensions and standalone HTML/CSS
environment: the author supplies layout styles and spacing; the host injects
playback-only CSS, without Report-reader safe-area handling. An isolated host
controller bounds each animation to six seconds. Standalone cards hold their final
frame for five seconds and replay while active; collection cards play once per
selection and retain the final frame until paging. The All Super Threads grid plays
each visible cover revision once, retains its final pose across redraws, theme
changes and lazy remounts, and replays once on each pointer entry. A new cover
revision receives its own first play. Leaving the grid suspends playback; other
Report surfaces keep their existing playback policy. Preloaded covers wait at their
beginning; offscreen/inactive covers pause.
The carousel begins its eleven-second dwell after entrance and WebKit playback
admission. See the [animation contract](../../design/overview.md), the
[Report contract](../../internal/plugins/applications/report/README.md#cover-cards)
and [production-component demo](../../demos/report-thread/README.md).

Super Thread browsing combines profile-local reading activity with the layout
of the current filter in the available window. Reading a report or a uniquely associated Thread can promote
the report. The Report renderer keeps a sliding cover, fading
metadata. The page count and hover navigation use stationary Liquid Glass
over the cover. The collection card shares the ordinary Report card's opaque
shell, metadata and emoji badge. Its member grid opens on a rounded regular
Liquid Glass panel with an opaque reading fill under Reduce Transparency.
See [Overview collection ownership](Sources/Host/Overview/README.md#viewed-application-collections)
and the [production fixture](../../demos/super-thread-carousel/README.md).

Production targets build with `xcrun swift build --package-path app/macos`.
The `ChiefProperties` target contains the native property tests. `make pbt-native`
checks [Overview geometry, collection budgets and deferred regrouping](Sources/Host/Overview/README.md#property-boundaries)
and [timeline scroll following](Sources/Shared/PluginUI/README.md#reading-and-execution-disclosure).
`make pbt-native-state` exercises mounted Overview convergence and
Harness settings in a graphical session. Run native checks serially.
`make check` runs static checks, builds and the routine properties. [PBT guide](../../tools/verification/pbt/README.md)
