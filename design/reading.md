# Native reading lifecycle

The [native package guide](../app/macos/README.md) defines reader policy across
Codex, Claude, Pi and OpenCode. The [WindowNavigation guide](../app/macos/Sources/Host/WindowNavigation/README.md)
owns route and return admission; [PluginUI](../app/macos/Sources/Shared/PluginUI/README.md)
owns shared reading components. [E2E-READ-001](../tools/e2e/README.md#current-scenario-contract)
automates mounted reader/successor/history/return semantics on the declared Codex
boundary. It does not certify exact pixels, every reader/loader or physical input.
IME, historical-fork input and uncertain-receipt recovery remain outside these
scenarios. Actual runs and their fixed revisions are separate evidence.

## Content and execution identity

Agent detail displays settled assistant replies and compact live follow-up
text/time rows. Initial/internal user input, plans and ordinary info/warning
notices do not appear. Pending permissions/questions and errors without a later
successful same-turn reply remain readable. Unfinished assistant bodies stay hidden until the message settles.
Running/waiting executions retain settled replies; terminal executions retain the
last non-error reply and an explicitly targeted reply outside work summaries.
Intermediate replies, failed tools and only step-sourced errors recovered by a
later settled reply with displayable text in the same completed execution and
user turn remain execution work; independent notifications and unrecovered errors
stay readable. Parent rows need positive native turn/order evidence; confirmed
child rows are excluded and keep independent diagnostics. Truncated, locally
captured steer and unproven records retain diagnostics.
Inherited history keeps its diagnostics because source execution
terminal state is unavailable. The Agent reader shows reasoning and tool counts when work is visible.
The window shows a manual steer in the running execution as soon as the composer
captures it. Each local steer reserves its final row height and enters from
18pt below with the 420ms reading replacement curve. The capture time belongs
to the command, so subsequent steers can enter independently and transcript
refreshes retain each row's progress. The entrance leaves scrolling to the reader's existing follow or
manual position. When the result anchor moves to a new tail row, the preceding
reply stays mounted at its measured height. [Send identity and ownership](composer.md#send-identity-and-ownership)

An output-free Codex Hook at submission or completion keeps its timeline
identity. Its start and successful end alone do not create a work summary.
The reader shows the execution status until there is a visible row. When
that row is the Agent's first reply, the last visible running status stays
in place while its Markdown prepares, including when completion arrives with
the reply. The completion time and usage follow the drawable reply.

Codex, Claude Code, Pi Agent and OpenCode each decode their own native protocol
and saved state into ordered transcript occurrences. The shared layout selects
replies by message identity. Adjacent text parts of one reply share one Markdown
document so headings, emphasis and links can cross a native part boundary.
Intervening reasoning or tool calls keep their position. Child-session messages
belong to execution work and an explicit visit can reveal the selected message.
Only a primary reply supplies the execution result and its directory preview.
Repeated native snapshots update their occurrence. Separate calls, messages or
diagnostics may legitimately have identical text.

The thread manifest carries a bounded preview, the turn resource supplies the
reading body, and an execution-detail resource carries deferred work. A terminal
turn retains message anchors, pending or independent diagnostics, and presence
for stripped bodies. The same layout selects visible rows after reopening.
Request forms use a common header and action layout. Each plugin owns its
native field types, permitted answers and response identity. [Adapter paths](../internal/plugins/harness/README.md#thread-markdown) · [Transcript layout](../app/macos/Sources/Shared/PluginUI/Conversation/ThreadTranscript.swift)

Current and historical documents resolve the title and author for their exact
execution. Missing historical titles use its instruction or timestamp, never the
mutable current Thread title. Outgoing and incoming title/author ink follows the
same vertical document ownership. Deferred data and optional detail loaders update
at one stable renderer site so loader availability does not replace the reader.

Source: [ThreadConversation](../app/macos/Sources/Shared/PluginUI/Conversation/ThreadConversation.swift),
[execution groups](../app/macos/Sources/Shared/PluginUI/Conversation/ThreadExecutionGroups.swift),
[Harness host](../app/macos/Sources/Host/HarnessHost/NativeHarnessThreadSurface.swift).

## Reading palette

Agent reading uses the shared thread palette: dark canvas `#232323`, surface
`#2b2b2a`, strong surface `#333331`, text `#d4d3cf` and strong text `#eeeeec`.
SwiftUI and AppKit/TextKit resolve the same palette; status, contrast and Reduce
Transparency keep their own rendering boundaries. Source: [NativePalette](../app/macos/Sources/Shared/PluginUI/Design/NativePalette.swift).

## Opening and return

The panel uses compositor-owned geometry and 420ms travel. Native animation-start
admits hidden preparation of an ordinary Agent reader while travel continues.
Drawing, input, accessibility, text entrance and secondary surfaces wait for
arrival and their own readiness. Report and Collection entries mount their
readers on arrival. The same Agent reader survives arrival. Both title anchors must exist;
coalesced native layout supplies the opening geometry. If reserving an Execution
Sidecard changes the horizontal landing during entry, the compositor can
redirect the flying title and emoji once from their presented positions to
the measured main-column anchors. Live window resizing admits the handoff
when panel travel finishes.

Opening a mounted Agent card in Overview carries its Regular Liquid Glass into
the reader. A live glass backing covers the entire source and destination
extent. One Core Animation aperture defines the visible edge throughout travel,
including during main-thread stalls. The compositor drives the rim and tint
on the aperture's clock. The card, aperture and settled main column share a
22 pt continuous corner. The reader's soft violet `accentSoft` tint fades in
between 42% and 92% of the geometric expansion, reaching 22% color opacity
in Light and 26% in Dark. Return and interrupted opening use the same
geometry-based tint and reach untinted glass before crossfading into the card.
The settled main column clips its backing and tint at the column's continuous
edge. The backing covers both widths when an Execution Sidecard opens or
folds. The Execution Sidecard has its own opaque 21 pt shell and glass launcher.
If Overview
has no return card, the reader fades in place. Reduce Transparency uses the
opaque reading surface. Reduce Motion skips card travel in both directions.
[Material handoff](../app/macos/Sources/Shared/PluginUI/Conversation/NativeAgentReadingGlass.swift) ·
[Card material](../app/macos/Sources/Shared/PluginUI/Cards/ThreadCardMaterials.swift)

The history index uses row metadata. A scoped reader constructs the selected
body through its Harness renderer. For inline content, copies of a row share
its first materialized view within that projection. A new projection owns a
fresh body even when the execution ID stays the same.

In an Agent main reader, a fresh vertical trackpad pull starting at either edge
previews the adjacent readable execution in contents order. Older runs enter
from the top and newer runs from the bottom. A gentle pull can start after
250 ms at rest. A brisk outward pull can start during rebound, with the preview
hidden until the new contact establishes its direction and travel. The full-width glass strip covers
the current page, including Close at the top. The strip and the fixed aperture
both use the Agent panel's 22pt continuous corners, including while a strip is
partially visible or withdrawing. It shows the target title, emoji
and a progress ring. A checkmark and haptic cue mark the release threshold.
Release opens one run through contents navigation and starts
at its heading. During the turn, the outgoing and incoming pages carry their
own rounded paper and border through the fixed main-panel aperture. Their
document viewports retain their scroll insets, and Close, the history rail and
the Execution Sidecard stay in place. Scrolling, cancellation, horizontal gestures, unphased wheels
and momentum alone preserve the selection. Short pages support either available
direction. Report uses the same gesture within its selected related execution,
and can continue into the [related list](#report-and-execution-sidecards) at either end of a Thread.
Single-execution Sidecards keep their own scrolling.
[Gesture and material](../app/macos/Sources/Shared/PluginUI/README.md#execution-edge-navigation)

Direct historical/result requests select their destination before the page stack
mounts. A never-visited current page need not acquire and construct its body
behind the historical page. Once visited, current/history scroll ownership stays
with that reader. Late anchors respect `userPositioned`; a new explicit request
starts a new positioning identity.

When a visible card supplies the return frame, reader ink fades over the first 80%, shell
travel reaches the refreshed source at 86%, and the final 14% crossfades to card
content. Closing before primary admission uses the opening-reversal path.
A mounted direct-input Dock closes its input gate, folds in the reading column,
and turns its Harness mark back to the eyes. Agent panel return prepares the
canvas immediately and travels while the Dock folds. A Report returning to a card waits for its mounted Harness mark to finish the turn.
If the source has left the refreshed Overview, Close skips the Dock and canvas
geometry waits. Without a visible destination, the settled panel and any Report
sidecards fade together in place over 160ms as Overview returns. Route/generation
identity fences all preparation and completion callbacks.

The reading parent uses the window's existing material, without capturing the
Overview bitmap. It keeps the native Overview owner and hides its host after
entry. Hiding is deferred out of `updateNSView` so AppKit focus handoff does not
reenter SwiftUI layout. Showing is synchronous during return preparation.
Hidden display projection/layout coalesces dirty state while the authoritative
catalog, membership, selection, drafts and task work continue. Return installs
current content and viewport. A card still in the projection needs a prepared
canvas layout before the host samples its frame.

Source: [page stack](../app/macos/Sources/Shared/PluginUI/Conversation/NativeReadingPageStack.swift),
[parent](../app/macos/Sources/Shared/PluginUI/Conversation/NativeReadingParentSurface.swift),
[return](../app/macos/Sources/Shared/PluginUI/Conversation/NativeReadingPanelReturn.swift).

## Data and native layout

Route prefetch uses the production manifest and at most one Harness-owned opaque
row scope. Host code does not parse a Harness timeline to invent that scope.
The Runtime client retains at most four ready idle live subscriptions for 30s,
with an 8MiB accounting budget. Idle wires continue processing patches. Pending,
failed, stale, gapped or oversized resources do not transfer. Releasing a consumer
retires its ID immediately; transfer gives the wire a fresh owner. The cache
owns data, never views, actions, scroll state, selection or Sidecards.

Changed opaque state validates/decodes off main. Same-thread prepared inputs and
state publish together; changing Thread starts a new admission. Native text and
AppKit mounting remain main-actor work. Read-only transcript views disable
Writing Tools. Finite parent width/height proposals are answered directly by
native carriers; unspecified proposals retain native sizing. Timeline geometry
has a narrow observation owner; precise scroll offsets are neither throttled nor
used to invalidate the entire parent timeline.

Source: [retention](../app/macos/Sources/Core/RuntimeReadingRetention.swift),
[timeline](../app/macos/Sources/Shared/PluginUI/Conversation/ThreadTimeline.swift),
[transition](../app/macos/Sources/Shared/PluginUI/Conversation/NativeReadingPanelTransition.swift).

## Report and execution Sidecards

Report commits folded layout, matching HTML query revision and WebKit main-frame
completion before related-card admission. Primary travel and layout must also
finish; a cancellable 200ms admission interval starts after readiness. WebKit
`didFinish` does not certify all later scripts/assets. Covering, replacing or
closing retires that visit. A body edit within an admitted visit uses the same
WebKit view. The previous page stays readable while the matching revision is
fetched. WebKit reloads the document at its existing address and the active
sidecard keeps its layout. The stable Report route remains exempt from composer
suppression during selected-execution handoff.

List state uses a 3:7 Sidecard-to-Report ratio; exact execution detail uses 5:5,
subject to shared width/stacking constraints. HTML stays mounted, anchored left,
and its viewport follows the Core Animation shell bounds through a display link
while the column is moving. The retained document reflows at intermediate sizes.
Pointer events and an active text-selection drag use the shell at event time.
Closing the Report freezes the current viewport
and the Sidecard aperture together. A selected execution waits for
scoped content and Markdown readiness, then fades one retained host over 200ms.
Hidden controls/accessibility cannot act. Streaming/retry does not replay the
entrance; unavailable/error content admits as readable content.
The referenced execution timeline adds 20pt above its standard document inset
and 22pt below it, both inside the scrollable document. The bottom clearance
uses the same spacing as the ordinary execution Sidecard's fixed bottom chrome.
At the scroll limit this leaves 34pt below the final row with the standard
12pt inset. Short executions stay top aligned. The floating Back control stays
anchored to the sidecard viewport.

In a related reader, the same gentle or brisk pull at the top or bottom previews the previous or
next readable execution in the displayed Thread’s contents. This works even
when the Report links only one Thread. At either end of that history, the
same pull can open the latest execution of the adjacent openable source in
related-card order. The displayed Thread locates its card after a contents
selection or a follow-up. Cross-Thread releases recheck the destination
through `report.relations`. A stale preview leaves the current reader in place.
On release, the outgoing reader keeps its visit, displayed content and scroll
position while the destination prepares. The right-hand viewport then turns
and lands at the destination heading. The retained reader has no input authority
during the turn.
The expanded Chief Bar stays anchored beneath that viewport through both
directions of travel, including a change of source Thread. The destination
reader must publish its exact input before Send or Stop can act on that run.
The Report document stays mounted and Back returns to the related list. Each available
card accepts a pointer click after its excerpt appears and after returning from a reader.

The Report visit owns the related list's prepared excerpts. An open related
sidecard prepares them even while showing an execution. List reveal waits for
the first related-list result and its current excerpt sources, with a progress
indicator during preparation. The list keeps its native scroll view enabled while
its cards reject activation until visible. Its first display uses a 200ms Core Animation
opacity track. Back reuses ready text even when the list rows remount. Preparation is
cancellable on source changes, folding, coverage and exit. Unchanged source text
is reused within the visit, and a source with no eligible excerpt needs no parse.

Sending from a finished or historical execution immediately turns the Report
sidecard to the submitted page. The old viewport moves up as the new one enters
from below. The new page shows the submitted heading and the source Harness's
inline connection status. The receipt binds the accepted execution to this same
page. Its prepared reader takes over in place after landing. A same-execution
steer keeps the reader and scroll position.

In the current related document, the mounted execution body owns the transition
from live work to the final reply and footer. The Agent reader offers **Show
work** only where visibility is adjustable and mounted content reports work.
The submitted heading stays in place until the execution ends and its generated
title is available. The title and Thread emoji then appear together.

The Report, sidecard column and open composer stay in place throughout the
handoff. The source draft accepts typing while the request is pending. The
destination owns actions only after its reader, exact input and column are ready.
Only an observed runtime cancellation target enables Stop. Rejection restores
the source run and draft. Folding, changing selection or leaving the Report
retires the submitted page's authority to navigate.

The Back button stays outside the
carrier and returns to the list. Exact forks and uncertain receipts retain the
[Runtime](../internal/core/runtime/README.md) and [client](../app/macos/Sources/Core/README.md)
authority boundaries. No guessed resend follows an uncertain outcome.

When an ordinary Agent opens with an eligible active execution, the selected
Sidecard reserves space for the previous execution in main during preparation.
The shell still fills the reader and the Sidecard aperture stays folded. Once
the main document and heading are ready, the first body fades in at its
prepared width while the main shell contracts and Execution unfolds from its
launcher. Later toggles use the current selection and retained document.
The Sidecard seat and rounded mask reverse from their displayed geometry.
The main shell and document center use the same Core Animation curve. In wide
Agent and Report Browser layouts, the divider handle follows the displayed
main edge. A drag starts at the displayed Sidecard width once it reaches the
320pt minimum. Dragging or resizing the workspace fits both panes immediately.
AppKit can query the view under a stationary pointer during window layout.
These queries read the visible aperture and leave the document frames in place.

When sending from the latest finished Agent execution, the displayed run owns
its title, answer, work visibility and scroll anchor until its successor takes
over. Execution opens when the Dock captures the send. The main reader stays
on the source even if the manifest already includes a newer row. For an exact
result, the receipt and catalog bind input to the accepted run within the same
visit. Folding or choosing another card during the wait takes precedence.
An exact continuation releases the send reveal when main displays the accepted
result. A visit that follows latest can also finish the handoff on a later
settled result when the displayed reader's full index places the accepted run
before it. Subsequent runs follow the current conversation, including when a
new catalog entry arrives ahead of its manifest row.

On ordinary execution completion, the active Sidecard folds to its real launcher
using the shared 380ms fold. The current native fold completion and destination
content readiness together release the 420ms downward page turn. Late content keeps the old main reader visible with the Sidecard folded.
Outgoing width is retained; the incoming reader lays out at destination width.
Handoff/execution identity fences cancellation, coverage, replacement and resize.
These transitions do not request editor focus.

Source: [Report presentation](../app/macos/Sources/Shared/PluginUI/Conversation/NativeReportSidecardPresentation.swift),
[execution scroll](../app/macos/Sources/Shared/PluginUI/Conversation/NativeReportExecutionScroll.swift),
[Agent workspace](../app/macos/Sources/Host/Sidecards/NativeAgentThreadWorkspace.swift).

## Keyboard navigation

With keyboard navigation enabled, a Super Thread can temporarily show its related execution list over the current right pane. The report, a mounted source reader, and its composer keep their identity on a canceled Command hold. Committing a source uses the row’s fresh relations query to choose the latest available execution. Uppercase K/J traverse readable executions of that source in place. Escape returns to the references, then to the opening grid or Overview. The ordinary agent reader uses the same older/newer ordering as its history controls. See the [Overview contract](../app/macos/Sources/Host/Overview/README.md#vim-keyboard-navigation).
