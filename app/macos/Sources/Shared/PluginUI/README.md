# Shared native UI

This target supplies design resources, Harness cards, Markdown reading, conversation layout, composer and forms to the macOS application. AppKit adapts native text, input and viewport behavior within the Swift package.

`NativeGeometry.overviewCard` defines the 320×196pt logical 1×1 cell shared by
Harness card ideal sizes and the Host Overview grid. Larger footprints add cells
with the 16pt gap;
typography, icons and corner radii retain their own metrics.

The timeline's floating Jump to latest control uses a 42pt circular interactive
regular glass target, matching the Sidecard launcher. Its bottom inset, navigation
action and localized accessibility label remain owned by the timeline.

Reading author labels use the validated owning Harness's native logo and name
from the host environment, independently of the recorded model and effort.
Without that identity they retain the text-only fallback. The shared label is
used in reading headers and turn footers, and exposes the Harness name to
accessibility while keeping the logo decorative.

During vertical history entry and return, the retained current document resolves
its title, author and running-work presentation from its own document row.
The TOC selection belongs to navigation/input routing; it cannot retarget that
document's header while its body is still visible. Each history document keeps
its own exact-execution heading and mounted-turn author preference. Pending
history content retains its normal loading state without borrowing another
execution's author. See the [reading contract](../../../../../design/reading.md).

`overviewCardSurface` supplies untinted native Regular glass for Agent and Super Thread bodies in both appearances, with a full-height reading shade in Dark appearance and an opaque palette fill under Reduce Transparency.
Opening an Overview Agent card in the workspace reveals a pre-sized live glass
backing through the compositor aperture. The rim and tint follow the same
animation as the aperture. The settled main column draws tinted glass behind
the current and historical documents. See the [material and
accessibility contract](../../../../../design/reading.md#opening-and-return).
`nativeRegularCardGlass` supplies native regular glass with an opaque palette fill under Reduce Transparency.
The [Agent card material demo](../../../../../demos/agent-card-glass/README.md) varies the
whole-card glass, tint and corner radius on the production Harness renderer. Super Thread
cards use the shared emoji-tinted Clear glass badge, including carousel pages and grid members.
The badge uses the shared 44pt diameter and top 12pt / trailing 17pt seat.

`nativeCollectionPanelHost` gives a canvas collection a workspace-sized reading
surface without creating a route or a native child window. Its environment
presentation owns one UUID-scoped visit, uses native source/viewport anchors to
convert camera geometry, and delegates travel, resize settling,
blank-margin dismissal and Escape arbitration to the existing reading stack.
Explicit Close refreshes the carousel source frame. The grid is the retained parent of a
member reader. Its activated card supplies the source and return frame for the
workspace’s shared Report transition. Back reveals the same grid and resumes
its controls. Callers refresh the contents when member facts change and retain
their own selection, playback and
data lifetimes.
The reading parent keeps a stable hosting root as the live Overview changes filters
and cards. AppKit can deliver the next click to the updated tag or card.
The collection parent remains mounted for those updates. Core Animation fades
the live Overview and Dock carriers over 420ms while the panel owns input and
accessibility. A return redirects each carrier from its current presentation
opacity. The shared compositor's auxiliary lane stays
outside the collection's regular Liquid Glass panel. The compositor carries
the glass through opening and return and uses an opaque reading fill with
Reduce Transparency. Close floats over the panel and
stays fixed while the member grid scrolls. The collection and a report opened
from it host SwiftUI content in window points.
Blank-margin dismissal ignores the full-screen window that carries the workspace’s
standard titlebar controls and nonfocusable accessories such as the window-sharing
indicator. Other visible focusable child windows, sheets, modal windows
and the press forwarded while closing an NSPopover still block dismissal.

Settings role editors can opt into `NativeSettingsEditorDrafts` and
`NativeSettingsEditorState` to retain incomplete plugin input across unmounts.
Storage is local to the Settings visit and interaction scope; complete values still
leave the plugin through its typed change callback. Entries can report incomplete
choices to the Host's close gate. Without that environment, the wrapper retains
ordinary view-local state, preserving other settings and onboarding behavior.

Moku's eye character is drawn by the Host's vector renderer. The sphere-specific
Moku Map uses no sphere PNG loader or Harness gradient palette;
application icon resources remain independent.

Adaptive color assets in `Resources/Palette.xcassets` match the normalized
production `pair(light, dark)` requests. `CloudMetalCompiler` checks literal
requests before compiling the palette with actool; `NativePalette.pair` is the
asset-name constructor. Direct native RGB colors do not require palette assets.

`NativeReportExecutionInputKey` carries the expanded Report execution's exact
reference, content/landing readiness and destination frame to its Host shell. It is absent in list, folded,
Browser and suppressed states. The Host converts that geometry through the same
passive native marker as Agent Sidecards and owns the composer and send routing.

`ThreadConversationInputTargetKey` publishes the main reader's actual selection,
entry request and motion readiness. The heading placeholder used during card entry clears this preference at its boundary. Only the task reader supplies a target for typing. Ordinary current documents follow latest;
explicit TOC/history/result visits retain their exact execution, including an
entry temporarily excluded into the active Sidecard. Row-only renders and
execution Sidecards do not publish another input owner. Unavailable or aggregate
history without an execution identity cannot silently become current input.

The target also identifies the displayed result when the active page has finished preparing and its selected execution has a mounted, settled Harness body. When input follows latest, the same target carries the full execution order from that reader's manifest, including rows excluded from main into a Sidecard. The Host can use that order to recognize a displayed successor to a locally accepted execution.

The resident Dock captures the submitted draft and its route
together. The shared draft persists each pending send under its initial
command ID. Settlement writes the editable successor and its cleanup marker
before the Host acknowledges the retained receipt. A reopened owner can
retry that acknowledgement without sending the successor. The optional
`didConsume` observer reports completed consumption to callers such as the
receipt replay.

`NativeComposerTextInput` keeps an unconsumed focus request pending while the
editor is unavailable or focus is suspended. Eligibility changes retry that
intent once; already consumed requests do not reacquire focus on passive
availability changes. Hosts can turn off automatic initial focus and supply
explicit requests independently of native click/Tab eligibility. See the
[execution focus contract](../../../../../design/composer.md).

The shared `NativePalette.thread` dark reading surfaces use a charcoal canvas,
progressively lighter content/interaction/composer fills and warm off-white text.
SwiftUI, TextKit and the panel transition resolve the same adaptive assets;
other readers consuming this palette share its dark tones. Light variants and
Overview/Settings palette definitions retain their existing values. Claude's
Overview workflow cards and Thread settings hints also consume thread surface
and muted colors, so those shared consumers use the same dark values. See the
[shared reading palette](../../../../../design/reading.md).

`nativeReadingEscape` preserves native editor/IME, menu, sheet, popup and WebKit
cancellation before reading navigation. Hosts can supply
`nativeReadingInputCancellation` to fold resident input first when native reading
owns Escape; returning `true` consumes that Escape without navigating the reader.
Pinned Agent-detail input returns `false` so the existing document/Sidecard
cancellation proceeds without folding that editor. Its host-owned editor/Dock
Escape callback closes the detail; generic reader cancellation stays unchanged.
The host's own input surface can use the same fallback after editor focus moves
to its controls. The callback does not bypass viewport/focus or transient-control
ownership checks and defaults to absent outside the host's scene.
`nativeReadingExitCommand` applies the same resident-input priority to SwiftUI's
focused-child exit route (including execution Sidecards and nested history),
using the shared native editor/marked-text/transient-control boundary. It does
not install another global key monitor or replace editor-specific exit actions.
The focusable history sidebar uses this route too: foldable resident input gets
first refusal; otherwise Escape returns to the current document directly.
Its Arrow/Return navigation and document-owned cancellation remain independent.

Thread and Report panels share
[`NativeReadingPanelCloseButton`](Conversation/NativeReadingPanelCloseButton.swift).
`nativeReadingPanelClose` places the 32pt circular target 14pt from the panel's
top-left edge. Pair it with `nativeReadingPanelViewport`: its default 48pt top
clearance keeps both scrolling content and native scrollers below Close. The
main Agent reader clears Close horizontally with the history
rail, allowing 22pt vertical viewport insets. Report uses 8pt insets on all
sides and `overlaysContent: true` for an opaque canvas backing under Close.
The Report host clips the viewport with a 14pt radius before applying its 8pt
insets, matching the outer panel's 22pt radius. Spacing outside the circle
is not a close target. The button uses the same native interactive regular
Liquid Glass as the Sidecard launchers, directly on the package's macOS 26 minimum;
no older-system material fallback is needed. It retains reading-palette icon and
pressed tint colors, disabled and increased-contrast states, with a visible keyboard
focus ring and caller-owned localized help/accessibility labels. Close uses
activation-only focus: pointer clicks do not acquire focus or flash the ring,
while system Keyboard Navigation retains focus indication and Space/Return
activation. Callers keep
their own close callback and Escape/navigation ownership; the button installs
no global keyboard shortcut. Agent Sidecards use the corresponding right-side
launcher as their open/close toggle and have no independent Close icon. Browser retains their activity toolbars and media/document actions.

`NativeReadingPageStack` optionally reports whether its retained parent is
participating in presentation and awaits host preparation before a settled-page
return. Opening/reversal remains immediate. Preparation shares the stack's route
generation and cancellation ownership; a late completion cannot close a replacement. Hosts without these hooks retain the same navigation behavior. Overview uses them
to coalesce hidden display work while retaining native controls and authoritative
state reception. Its opt-in `isolatesParent` surface keeps that state in a
separate native host. Once a panel settles and its live heading owns the identity
ink, it hides the live host without capturing a bitmap. During travel the
[retained Overview surface](Conversation/NativeReadingParentSurface.swift) submits
Core Animation tracks for its opacity, a black shade reaching 14% opacity, and a
Gaussian blur reaching 5 points. The parent fades fully out, exposing the window’s
existing ultra-thin material. The displayed parent opacity supplies the starting
visibility when a return reverses. The settled host releases its blur filter. Resizing leaves the
hidden card tree's viewport unchanged. Return preparation unhides the same host,
applies the latest environment and viewport, and waits for the existing canvas
receipt before sampling the destination. Return travel fades the refreshed cards
back in. No snapshot allocation or CPU rasterization blocks reader admission. Freezing closes native hit testing, accessibility and viewport updates immediately;
the already-transparent parent's native hide is coalesced onto the next main-queue
turn. Hiding a focused host inside `updateNSView` makes AppKit traverse key views
and re-enter the SwiftUI geometry graph still being updated. Returning or retiring
the host invalidates that pending hide. Nested reading stacks keep their existing parent presentation. The retained native host consumes the viewport already assigned by the workspace
and disables its own safe-area regions. Applying the titlebar inset a second time
would shorten and clip the Overview canvas below the full-content window's top.

Panel opening freezes Overview display projection immediately. The panel's
position, rounded aperture and closing fade run on Core Animation layers in
[NativeReadingPanelTransition](Conversation/NativeReadingPanelTransition.swift),
with ordinary Agent card readers preloading only after the native animation-start
callback. Their host stays transparent, hit testing and accessibility stay closed,
and reading controls are not registered until arrival. Primary Markdown and
TextKit preparation therefore overlap compositor-owned travel without advancing
text entrance or secondary surfaces.
Report and Collection entries mount their readers on arrival. The retained reader has one stable native hosting view after admission;
its environment comes from the enclosing SwiftUI surface and its layout width
stays at the destination width throughout return travel. Reversal samples native
presentation layers, and generation-fenced completion cannot admit or close a
replacement route. Resize, cancellation and inactive scenes
settle through the reading stack's existing ownership. Conversation history opens and returns on native carriers.
When one historical execution replaces another, the [replacement viewport](Conversation/NativeHistoryReplacementViewport.swift)
retains both documents and slides them vertically on separate layers. A new
carrier draws when its native travel is submitted. A reversal
starts at their displayed positions. Only the destination can report readiness
or receive input on arrival. Horizontal
non-panel navigation samples its shared progress on display callbacks. Returning refreshes the retained Overview
before starting a settled panel's close.

The stack publishes `nativeReadingEntranceReady` from that actual completion
boundary and, when present, the existing title/emoji ink handoff. An execution
selected during preparation reserves its column in the main document. The
full-width shell and folded aperture commit before auxiliary motion begins.
`NativeReadingEntranceStage` invalidates its queued callback on disable,
detach or replacement. Agent detail
also waits for `NativeReadingContentStatusKey`: only the active main document
contributes readiness, and pending Markdown parsing or loading placeholders
keep the gate closed. Loaded empty/error states can finish without Markdown.
Agent loading placeholders keep the gate pending even alongside loaded sibling
rows and during their visual grace period. The identity-only reader cannot
admit content. Agent main readers fade only their first readable timeline body in with the
same 200ms ease-out opacity timing as Report referenced readers. Admission
waits for arrival and content readiness for both running and completed executions;
loading remains visible while data prepares. Readiness is latched once per
reader visit, so streaming, retries and history changes do not replay the fade.
The timeline toolbar (including title, emoji and header controls), history rail
and scroll container stay visible; the title/emoji handoff never fades again.
The transparent preparation frame excludes hit testing and accessibility.
A Core Animation opacity mask reveals the mounted rows. Their scroll anchors,
layout, focus and reading preferences stay in the timeline. Inactive scenes
settle the fade immediately while preserving readiness rules. See the
[reading choreography](../../../../../design/reading.md)
for lifecycle and readiness details.

`ThreadDeferredExecutionContent` keeps the same mounted row when an active
response becomes a completed `deferred-execution` envelope. Only its content,
presence facts and execution-detail loader change; the reader's decode state,
Markdown tree and native text selection survive settlement. A mounted Claude,
Pi or OpenCode row starts a new read when its key, scoped payload, thread
metadata, reading target, Git status, execution presence or detail-loader
availability changes. Arrival of the parent manifest alone preserves an
in-flight or completed row read. Deferred groups
still own separate detail leases, and malformed envelopes remain rejected.
The [Markdown ownership contract](../../../../../design/markdown.md) describes
the stable render site. No settlement correctness replay is configured here.

Codex reading validates and decodes each changed opaque state on its background
actor before publishing its immutable typed result. Superseded and unmounted
requests cancel delivery. Collapsed execution work also skips native row
construction; errors, final replies, disclosure and canonical content keep their
existing policies.

`NativeComposerTextInput` accepts an optional native `placeholderIcon` beside its
placeholder string. Both disappear when text is present and are decorative,
pointer-transparent and hidden from accessibility; the plain placeholder string
remains the editor's accessibility label. The icon does not enter draft, paste,
selection or IME state, and does not change native editor identity.
The icon's square seat has an explicit first-text-baseline guide: its center
aligns with the system font's cap-height center on the first placeholder line.
This replaces provider-dependent vector/SF Symbol baseline defaults, preserves
each Harness mark's aspect ratio and artwork, and keeps multiline placeholders
anchored to their first line rather than centering the icon on the whole paragraph.
Hosts can set `placeholderLineLimit` independently of the multiline draft editor.
Moku uses one line with tail truncation and trailing editor clearance; the optional
placeholder icon retains its fixed square seat when the text is compressed.

The shared composer admits a text part up to 1,000,000 UTF-16 units after
boundary trimming. A catalog path rendered as Chief text counts toward that
part. Directory mentions and file parts are separate. An oversized draft
remains editable and durable while Send and Return are unavailable.

## Harness transcript

The five Harness plugins supply ordered semantic items to `ThreadTranscriptLayout`.
It selects the visible message anchors for live, terminal and historical views.
`ThreadTranscriptBody` renders user and assistant Markdown, steer text, reasoning,
reviews and diagnostics. `ThreadTranscriptActivities` builds grouped tool rows.
`ThreadRequestHeader` and `ThreadRequestActions` give pending requests a common
presentation while each plugin validates the response. [Adapter inventory](../../../../../internal/plugins/harness/README.md#thread-markdown) · [Reading rules](../../../../../design/reading.md#content-and-execution-identity)

## Reading placeholders

[NativeReadingPlaceholder](Conversation/NativeReadingPlaceholder.swift) separates
whole-surface loading from inline loading. Host resource admission and initial Harness
manifest or materialized-state decoding center their placeholder within the available reader
viewport; scoped turn loading stays inside the timeline's existing reading
column. Inline placeholders reserve only their text/padding height, independent
of eventual short or overflowing content. Neither form imposes a fixed width.

The shared [surface loading view](Design/NativeSurfaceLoading.swift) centers the
bowl of the skillet above its optional localized caption. A 250 × 152 pt
transparent canvas fits proportionally in smaller viewports. At full size the
pan paints about 191 pt across, matching the visible width of the Running
empty-state skillet. Three agents leave the rim in sequence and settle into
the pan as it rebounds. The workspace loader shares its bowl and handle with
the [Overview empty status](../../Host/Overview/README.md). Both presentations
use the same toss clock while the catalog opens. [Native skillet layers](Design/NativeSkilletArtwork.swift) play the agent trajectories, the pan and the sleeping artwork on Core Animation. Visibility and layout changes synchronize the resident artwork with its clock. Agent configuration notices use the same mark at 32 pt, with the adjacent localized text providing their accessible status. The reading placeholder
shows it after a cancellable 180ms grace period without taking focus or pointer input. Its layout is reserved during the delay,
and it is absent from accessibility until visible. Unmounting cancels the delay
and resets visibility; errors and retry controls appear immediately. The shared
semantic palette and locale follow the reader. This is presentation state only:
content acquisition, decoding, caching and resource release are unchanged.
See the [recording review and validation limits](../../../../../design/reading.md).

The Agent reader offers its work visibility control when visibility is adjustable
and a mounted turn or background section reports displayable work. Pending
scoped content can enable the control once it reports work. Summary admission
and background terminal/task presence determine availability independently of
the current work toggle.

Agent execution summaries suppress a group only when every member explicitly
reports no summary content and no positive reasoning usage is reported for that
group. Empty reasoning and completed Hooks without output qualify. Codex also
treats a running Hook with no output or tool identity as bookkeeping. Hook
output, failures, cancellations, tool calls, other activity kinds, interactions
and unknown rows remain admitted. Classification follows content and native identity rather
than position or zero counts. Lightweight Codex/Claude history carries output
presence independently of stripped detail. Agent summary rows use the lightweight projection. See the [contract](../../../../../design/reading.md)
for the current execution-summary admission rules.

Execution summaries label execution-scoped reported reasoning usage as “总共思考
N tokens” (“N reasoning tokens in total”). Running executions show only usage
already reported by model calls, not an estimate of the unfinished call. Each
provider owns accumulation: Codex persists finalized counts keyed by response
ID from execution admission onward (never sums `tokenUsage.last` or session-wide
`tokenUsage.total` snapshots); Pi uses its existing `executionUsage` aggregate,
including lightweight history; Claude uses its per-message replacement-map
aggregate; OpenCode sums its current per-message usage and separate compaction
usage once, including compact projections. Codex, Pi and Claude suppress the count when a reported usage sample lacks
reasoning. OpenCode admits native usage only with an explicit reasoning metric;
its Go wire format omits a known zero (`omitempty`), so absence within an admitted
usage object means zero, while absence of the usage object remains unknown. Empty Codex
sample maps and executions without a trustworthy cumulative source also omit
it; historical/pre-change Codex last-call usage is not relabeled or reconstructed.
Counts survive persisted history/fork projections when the cumulative data is
present. An explicitly reported zero remains zero.

## Execution edge navigation

The [edge pager](Conversation/ExecutionEdgePager.swift) observes precise,
phased wheel input beginning on the active Agent or Report execution timeline. After
250 ms at rest, a fresh outward pull can reveal the preview immediately. A fresh
contact beginning at either edge, including during elastic rebound, can qualify
earlier. Within 160 ms of gesture start it must deliver at least three outward,
vertically dominant samples totaling at least 36 points after vertical axis lock.
Until confirmation the scroll view handles these samples and the strip stays
hidden. At confirmation the document returns to its edge and the full measured
distance appears on the ring. Arrival, momentum and waiting alone never reveal it. Both edges can qualify on a short
page. Leaving the edge, changing the reading target or closing the reader resets
eligibility. Direct outward travel on an eligible contact reveals a [Liquid Glass title](Conversation/ExecutionEdgeFeedback.swift), with
an opaque surface under Reduce Transparency. The full-width strip is 109.2 points
tall at full extension. It shares the Thread heading’s fixed 44-point emoji
and 40-point Inter title (weight 650, tracking −0.8 pt). The title uses up to two lines. Beside it, a 16-point direction label and
a 20-point semibold instruction sit alongside a 32-point ring with a 16-point glyph. The main panel
paints the strip over the document and Close button.
In the Agent main panel the strip and its fixed aperture use the same 22-point
continuous corners as the reader shell. The aperture preserves the panel's
outline during partial pulls and retraction. The moving strip clips its title ink
inside its shape and draws the glass rim outside that content clip.
The strip follows each claimed outward delta directly. On release, Core Animation carries the mounted strip past its edge over 160 ms. A new pull immediately takes over at its own measured distance.
Claimed outward deltas advance the progress ring while the document stays at its edge. Arming changes the arrow to a checkmark
and requests alignment haptics on supported hardware. The primary axis locks for the
contact. After 144 points of accumulated outward travel the strip offers
release to open. Reversing to 112 points or less disarms it. A change of
source or available neighbors cancels the contact. The monitor survives a page
replacement to consume the committed gesture's trailing momentum. In Agent
detail the same history selection as the contents index owns loading, input
and page travel. A committed edge visit to the retained current page also
requests its heading. Report first takes adjacent readable executions from the mounted Thread. Its
[related list](../../../../../design/reading.md#report-and-execution-sidecards) supplies
the next card in a direction only at that end of the Thread. Both destinations
open at a pinned execution heading. Vertical pulls starting over a
horizontal-only viewport, such as a Markdown table, use the enclosing timeline’s
edge and accumulated distance. Horizontal contacts stay with the viewport. The
contents index, nested vertical viewports and single-execution Sidecards keep their own scrolling.
[Mounted native replay](../../../../../demos/execution-overscroll/README.md)

## Scrollbars

[NativeScrollView](Design/NativeScrollView.swift) is the opt-in SwiftUI viewport;
`NativeStyledScrollView` is its AppKit counterpart. Both install native mini
`NSScroller` subclasses that suppress only `drawKnobSlot`, including its hover
highlight. The system owns knob colors, hover/tracking, fade timing and
accessibility rather than a custom thumb or gesture. The subclass explicitly
supports overlay scrollers; overriding the entire drawing method would break
AppKit's independent knob fading. AppKit's preferred style preserves Always,
When Scrolling and Automatically based on input device, including live
preference/device changes.
Overlay knobs appear during scrolling and hide afterward, remaining available
during native hover/drag tracking. In AppKit-owned viewports and the scoped
TextEditor/List adapter, a persistent (legacy) system style keeps its scroller
resident so its native gutter stays reserved at every content height:
crossing the overflow threshold neither narrows the viewport nor shifts centered
content or rewraps text. The trackless slot and AppKit's empty knob paint nothing
until scrolling is possible. Accessibility and device preferences take priority
over automatic hiding. No global appearance, swizzling,
window-wide traversal, wheel monitor, preference write or replacement scroll-position model
is involved. Light/dark, Increase Contrast and Reduce Transparency
stay on the native rendering path; this component adds no animation.

`NativeScrollView` leaves `autohidesScrollers` with SwiftUI, while still installing
the trackless mini scrollers and following the preferred native style. SwiftUI
must own both indicator visibility and the document-width proposal: forcing a
resident AppKit gutter while its initial document is empty can leave loaded
content measured at full width until the first scroll. In legacy mode its gutter
is allocated when content becomes scrollable, rather than reserved for short
content. The main Agent reader centers its column in the full viewport, so a
persistent scroller occupies the trailing margin. Other SwiftUI readers that
use the scroll content width can receive a narrower proposal during loading.
Explicit hidden indicators remain SwiftUI-owned.
The AppKit subclass and scoped control adapter retain their resident-gutter policy.

No native scrollbar correctness suite or windowless styling replay is
configured in this source tree. The resident AppKit gutter and SwiftUI-owned
indicator/width policies above are implemented boundaries, not passing GUI
evidence. Content readiness requires actual native document/viewport geometry.



The SwiftUI adapter is a noninteractive background **inside its own content**.
Do not attach it outside a viewport: nested code/table panes must configure their
own scroll view rather than the surrounding timeline. Existing `ScrollPosition`,
`ScrollViewReader`, geometry callbacks, bounce policies and enabled axes remain
at their callers. Each wrapper refreshes its own scroller after layout, since
SwiftUI may install or replace it as content grows. Nested viewports remain
independently scoped. Explicitly hidden navigation/chip indicators stay hidden.

`nativeControlScrollbars()` opts in a SwiftUI `TextEditor` or `List` that owns
its own internal viewport. Apply it directly to that control; an enclosing
`NativeScrollView` cannot style nested editors. Paired background/overlay markers
bound the control's native children even when SwiftUI flattens siblings. Deferred,
coalesced configuration handles mounting and replacement without traversing the
window or configuring adjacent controls. Native text bindings, table selection
and the responder chain stay with SwiftUI/AppKit.

Inventory and integration boundaries:

| Owner | Scrollable surfaces | Integration |
| --- | --- | --- |
| Shared conversation / execution Sidecard | Timeline, activities, Markdown code and tables | SwiftUI wrapper; the timeline owns scroll position, follow behavior and cursor deferral |
| Shared composer | Native multiline editor, attachment strip, host file picker | AppKit subclass and control-scoped List adapter; attachment indicators remain hidden |
| Settings and shared selects | Main form, section strip, agent/error detail, native textareas, option and model menus | Wrapper/subclass only; bindings, validation and menu focus unchanged |
| Moku | Talk and interaction bodies | SwiftUI wrapper |
| Overview | Horizontal folder bar | Native scroll wrapper with hidden indicators. The Host routes vertical filter swipes across the window. |
| Git | Worktree/file list, diff reader and synchronized horizontal code panes | Wrapper/subclass; line selection and horizontal synchronization remain owned by Git |
| Plugins | Report relations, OpenCode process, Browser annotation list | Wrapper; Browser comment TextEditor also uses the control-scoped adapter |
| Harness interactions | Codex JSON elicitation, Claude permission/elicitation/reply and OpenCode permission/custom-answer editors | Control-scoped TextEditor adapter; form state, validation and actions stay with each Harness |
| WebKit Browser | External documents, frames and page-owned overflow | WebKit and the page own scrollbar styling |
| Report HTML | App-owned custom-scheme documents, textarea and nested overflow | `NativeWebScrollbarStyle.reportScript`; thin, trackless native controls; external frames remain page-owned |

Report's `reportScript` selects thin WebKit scrollbars with transparent tracks
and foreground-based thumbs in app-owned documents. A custom-scheme ownership
guard excludes external pages even after main-frame navigation; app-owned frames
use the same policy. Existing navigation continues to reject blank/srcdoc URLs.
WebKit retains scrolling,
tracking, fading and system display preferences. The viewport foreground follows
body styling, and nested overflow uses its own text color. Constructed stylesheets
support restrictive CSPs; shadow roots, custom canvas scrollbars and external
frames remain document-owned. The Browser does not inject scrollbar styles into
external pages. The expanded Overview relations list uses `NativeScrollView`;
the collapsed card is clipped and the onboarding illustration does not scroll.

Settings, the general model selector, and Thread Detail TOC are parallel
work areas. Changes here are limited to viewport construction and removal of
local style overrides; do not replace their page structure, state or navigation
when integrating. A new TOC/model menu should use the same wrapper or AppKit
subclass and retain its own selection/reveal logic.

## Reading and execution disclosure

Ordinary Agent Thread opens at the latest content bottom when its execution is
running, including a default execution link and returning from the history TOC.
Completed/history executions keep their existing heading or requested position;
explicit message links keep their message anchor. The four Harness adapters carry
message-target presence independently of asynchronously resolved anchors.
`ThreadConversation` owns this navigation policy; `HarnessMessageTimeline` owns
initial placement and follows content/viewport geometry through scoped row loading,
projection and Markdown layout. During a native drag or deceleration, moving up
into the document releases follow, even by 1 pt. A spring back from beyond the
bottom keeps following while the viewport is at or past the end. Scrolling back
down to within 1 pt of the bottom resumes follow. A stationary reader in history
keeps their position as a reply finishes. The jump button appears at a bottom
distance of 64 pt or more when the live reader allows it. Explicit reading scroll
controls take ownership of the offset. Returning to the running document or
choosing “Jump to latest” enables following again. Ordinary following and initial
positioning are immediate. The explicit jump uses the native clip view’s Core
Animation bounds-origin animator for 350 ms. The glass button fades while the
clip view moves to its fixed destination. AppKit retains scroll geometry, text
layout and selection. Completion aligns to the current bottom to include any
growth during the jump. A new manual scroll takes ownership at the displayed
offset. Hiding the reader invalidates the old completion.
Explicit reading visits retain position ownership while their anchors
resolve, including when an inline historical execution stops pausing follow.
Generic execution changes cannot supersede that visit. This does not change
reading-stack motion or projection/resource ownership.

Main reading also scopes its default position to the displayed execution. The
first conversation index can move a live execution into its Sidecard after main
has already opened at the live bottom. When that changes the main document to a
completed execution, the timeline releases the old follow state and returns to
the heading unless the user or an explicit reading visit owns the position. Finishing an execution without changing the displayed document keeps the current
position and final-output following; live Sidecard output retains its own follow
behavior.

The first reading request is resolved before mounting the page stack. A direct
history/result entry therefore starts on that document without first mounting
current or sliding from it. A never-visited current document is not acquired or
rendered behind that entry; an already mounted current reader remains retained
with its scroll state. Explicit TOC navigation still admits current for the
existing return transition. Result links keep their reply anchor rather than
forcing the document heading, and manual scrolling takes ownership even before
a non-following request's delayed anchor arrives. A new request may locate again.
See the [reading ownership contract](../../../../../design/reading.md)
for the implemented ownership boundaries.

The timeline keeps exact scroll geometry in a view-owned observable reference.
Only its small reading-control registration reads that geometry during view
construction. Native offset updates therefore refresh the control descriptor and
stale-handle fencing without rebuilding the document's row tree. Follow, locate,
prepend retention and relative scroll commands still read the latest geometry;
visible-row projection is shared by the document and registration per body pass.
See the [scroll contract](../../../../../design/reading.md)
for the measured update counts and the remaining validation limits.

The Agent reader withholds assistant reply bodies while their native
message status is `streaming`. While an execution is running or waiting for the
user, each settled message renders its complete Markdown; a later streaming reply does not replace the
last settled reply. Once the execution terminates, intermediate ordinary replies
join execution work: hiding work removes them, and showing work includes them
only in the shared summary. The last non-error reply, pending interactions and
errors without a later successful same-turn reply stay readable. When a Harness
explicitly attributes an error to a recoverable execution step, and it sits
before that turn's last settled reply with displayable text in a completed
execution, the error becomes execution work; expanding work keeps the original
rows. Independent error notices, errors after that successful reply, terminal failures and
errors from a running, failed or interrupted execution remain readable. Main-
session user messages start a new turn, so a follow-up never covers an earlier
turn's error. Only parent rows need native turn/order evidence; confirmed
child rows are excluded from that proof and keep independent diagnostics.
Truncated, locally captured steer, stale native evidence and unproven history
retain diagnostics.
Inherited read-only history keeps its diagnostics because it lacks
a reliable source execution terminal state. A message visit carries its resolved anchor
through current and historical readers and admits that target reply without
revealing sibling work. Native lifecycle, rather than reader focus or footer
timestamps, determines this transition. Failed/cancelled messages retain their
available text. Pi
also releases retained text when its owning execution terminates, because that
Harness can leave a message marked streaming after settlement. OpenCode applies
the gate to reply text parts, including child sessions, without hiding reasoning
or tools in the same native message. Execution status, pending interactions,
reasoning/tool records, composer and backend event delivery retain their own
lifecycles. The four Harness readers apply this policy before Markdown rendering.

The following streaming renderer capability is separate from Agent Thread reply
admission. Ordinary Agent main and Execution Sidecard readers withhold unfinished
assistant bodies before rendering, so they show neither token-by-token text nor
streamed pages. Their running-execution updates display newly completed messages.

[Reading/NativeMarkdownView.swift](Reading/NativeMarkdownView.swift) renders message-level streaming content as literal selectable text only when no reading viewport is known. For callers that admit streaming content and supply `nativeReadingPageCapacity`, [Reading/NativeStreamingPage.swift](Reading/NativeStreamingPage.swift) instead holds the open page back until it closes. Streaming revisions do not enter the ordinary Markdown parser; a settled prefix is parsed at top-level block boundaries and published one page at a time. On settlement, rich rendering resumes; obsolete parsing results cannot replace a newer streaming revision. Completed messages remain rich even while another message in the turn is active.

A streaming page is the visible content height of the owning `HarnessMessageTimeline` (viewport minus its fixed top/bottom insets, in points). Only complete top-level blocks are parsed, so a page break can never fall inside a fenced code block, table, list, blockquote or indented code block; an atomic block that alone exceeds a page is revealed whole. The open page stays invisible until the next settled block would not fit (or its measured height already fills the page), and completion flushes the remainder after reparsing the whole source. The reparse resolves reference definitions and footnotes that point at later chunks; pages rebuild only when that whole-document result differs from the already displayed blocks. Flushes reuse `NativeReadingPageTiming.replacementAnimation` for the vertical page entrance. A message that is one unsplittable block (for example a single long list or an unfinished paragraph) therefore appears when that block closes or at completion; multiple chunks in one state update coalesce into one flush. Because only closed blocks render, a following timeline's content height and follow scroll change at page flushes, not once per streamed token; the follow, pause-on-user-scroll and jump-to-latest contract is unchanged and settles after each flush.

[Reading/NativeMarkdownParser.swift](Reading/NativeMarkdownParser.swift), [NativeMarkdownText.swift](Reading/NativeMarkdownText.swift) and [NativeMarkdownTypography.swift](Reading/NativeMarkdownTypography.swift) own parsing and native text layout. Inline-code URL links retain link actions and selection. Mermaid fences display source. Native selection follows the active text view and the system window/application focus. Local absolute paths and local `file:` URLs render image syntax and add an inline preview below ordinary file links, while retaining native link actions. Local files bypass attachment resolvers and network loading; the composer ImageIO thumbnail loader decodes off the main actor (2048px maximum edge, 64MiB source limit). Text attachments fit the reading width and a 480pt height while preserving aspect ratio. Missing, unreadable and non-image sources retain their link/alternative text. Remote file hosts and executable URL schemes are rejected; relative paths have no inferred filesystem base. Local rasters live only with mounted Markdown blocks and refresh on remount.

Markdown tables reserve the native mini horizontal-scroller gutter in their
measured content height when the system prefers persistent scrollbars. SwiftUI's
horizontal viewport otherwise measures only the rows, while AppKit subtracts
the gutter from the visible height and clips the last row. Overlay scrollbars
reserve no space; preference changes update this reservation. Row wrapping
and adjacent block spacing use the measured heights of mounted rows. Tall tables
in reading timelines admit distant row groups as the reader scrolls. Their
horizontal scrolling and cell selection use the same native views on a return visit.

Fenced and indented code retain their source lines without soft wrapping.
The mounted code viewport passes the reader’s SwiftUI locale into its native text view.
[`NativeMarkdownCodeViewport`](Reading/NativeMarkdownCodeViewport.swift) owns
the TextKit document's natural width and its AppKit horizontal viewport together,
so long lines remain reachable without widening the reading column, including
inside lists. It uses the shared native trackless scroller and reserves the
persistent mini gutter in its measured height; overlay scrollers consume no
space. Vertical wheel input continues to the reader, while horizontal and
Shift-wheel input belong to the code viewport. Selection retains source
characters and the block's Copy Code action retains the complete original
source, including its terminal newline. Inline code keeps its existing wrapping
and padding policy. See the [code viewport contract](../../../../../design/markdown.md)
for headless evidence and verification limits.

Absolute local HTML destinations and local `file:` HTML URLs retain the same
native link action throughout paragraphs, headings, lists, quotes, table cells,
reference links and footnotes. Inline code containing one such destination is
clickable like an inline-code HTTP(S) URL, including paths with spaces. Ordinary
unlinked filesystem text and fenced code remain literal. File URL queries and
fragments survive rendering; absolute paths treat `?` and `#` as filename bytes
(use a file URL for navigation suffixes). The shared PluginAPI parser decodes
path escapes once; the Browser/Host validates filesystem eligibility on opening.

Markdown source preprocessing preserves code characters and recognizes footnotes
before entity decoding; escaped syntax stays literal. Labels containing whitespace remain ordinary reference links rather than footnotes. [Reading/NativeMarkdownSourceMap.swift](Reading/NativeMarkdownSourceMap.swift) records each physical line's content start as bundled cmark consumes its quote/list prefix. Inline positions map through the retained raw block lines after reference definitions are removed, so lazy continuations, Setext, tabs and multiline literals share one source mapping rather than fixed column adjustments. BOM removal and NUL replacement retain physical byte provenance for every input line, including nodes without paragraph traces. Table cells also map their whitespace trimming and escaped pipes back through those input coordinates; a read-only parser hook observes each row’s actual container prefix without changing the AST. Paragraph-to-table promotion retains the complete original trace for both header cells and the synthesized preceding paragraph. Bare-URL rewrites stay within the original cell, preserve destination escapes until cmark decodes them, and escape generated pipe syntax so later cells cannot be swallowed. The mapper directly declares the already-bundled cmark 0.9.0 and isolates access to its exposed parser/block state; cmark source positions are an explicit parser/renderer boundary. The [parser benchmark](../../../../../tools/verification/markdown-reading/parser/README.md) compares the presentation trees for its measured inputs. Parser cache keys, stored SwiftUI inputs (including message and code-block wrappers), document revisions and rendered text comparisons preserve raw UTF-8 identity, so canonically equivalent Unicode sources cannot substitute URL or copy bytes. Footnote labels use Unicode
case folding and opaque URL-safe destination identities, including literal percent
sequences. Lazy paragraph continuations remain in their note. Bare HTTP(S) URLs
retain Markdown punctuation in their paths. Image alternative text flattens inline
formatting and is preserved by native partial copies. Selection, Select All and
copy belong to the active paragraph, code block or table cell; dragging does not
join selections across blocks. The document context menu's Copy Markdown action
still copies the complete source. List marker widths and table inline-code padding participate in actual
layout measurements. Inline code keeps its 5pt edge padding with the adjacent
code text at word breaks; long code still wraps using native TextKit rules. Its 3pt rounded background is painted separately for each visual line segment,
bounded by the actual code glyphs rather than selection rectangles extending to
the line edge. Padding-only fragments in extremely narrow containers paint no
background. Characters, link attributes and native selection remain in the text
storage, and Copy continues to omit the synthetic padding cells. Footnote returns reveal references through nested table and
conversation viewports.

`NativeMarkdownView` reports a requested document token after the parsed blocks have been applied.

[Conversation/ThreadConversation.swift](Conversation/ThreadConversation.swift) and [ThreadTimeline.swift](Conversation/ThreadTimeline.swift) organize reading from the Harness's public turn index. [ThreadExecutionGroups.swift](Conversation/ThreadExecutionGroups.swift) presents adjacent execution rows under a summary with reasoning/tool counts and reported reasoning usage. Only the latest process summary in the running execution carries a left-to-right text highlight, and only while it is also the final message-stream group. Harnesses classify the native tail before withholding streaming replies; a later assistant reply stops the sweep immediately, including before its text is mounted. OpenCode checks the last native part because replies, reasoning and tools can share a message. The 64pt band uses opaque strong reading ink with a broad center and soft edges. Only while motion is admitted, its text base uses 55% muted ink so both sides of the band visibly recede; the wrench keeps normal ink. Inactive scenes and pending entrance restore normal static ink. Colors follow the light/dark palette; earlier groups, history, completed/interrupted/failed executions and waiting-for-user states stay static. Harnesses supply execution-running state separately from reader activity. The text mask clips a [native gradient layer](Conversation/ThreadExecutionLoadingSweep.swift). Its position animation holds off the far edge for 250 ms per cycle. Removing the running or entrance gate, losing the active scene or detaching the view retires the sweep. The decoration adds no accessibility content or hit target. The highlight travels at roughly 180pt/s with a short gap between passes, without animating the wrench or changing text layout. In Agent detail, the reading header's execution visibility control shows only this summary: nested Used tools group titles, Hooks, tool calls, commands, reasoning bodies and failed-tool diagnostics are details and never mount. Agent-only background terminal/task sections likewise show static counts/status rather than commands or descriptions, and hide with work; task failure is not a standalone Harness error. Summary-only historical groups do not acquire the scoped loader in [ThreadDeferredExecution.swift](Conversation/ThreadDeferredExecution.swift). The full member-row presentation uses scoped historical demand when explicitly selected. Execution membership takes precedence over attention styling, so a tool failure cannot escape the visibility group. Standalone errors and pending interactions keep their own timeline rows; a visible nonmember splitting a native run receives distinct summary identities. The summary itself has no disclosure arrow, hover treatment, keyboard focus or accessibility/reading action. Individual activity disclosures on other conversation surfaces retain their existing behavior.

The Report submission page's connection label and an otherwise empty turn's
inline status use the same 16pt Inter text style. When a running Agent's only
visible row is its first reply, that status fills the reply's place until its
Markdown is ready to draw. If completion arrives during preparation, the
reader keeps the last displayed status and admits the footer once that reply
is drawable. The localized connection
phrase and the Harness display name form one text element. Both surfaces reuse
the summary's `ThreadLoadingTextStyle`, including its light/dark ink, 64pt band,
180pt/s travel, 250ms gap and motion/entrance gates. All Harnesses use the shared
turn renderer. Settled, failed, interrupted and waiting states remain static.
Real content replaces the pending label and removes its animation without
changing admission.

[ThreadSteerMessage.swift](Conversation/ThreadSteerMessage.swift) presents explicit
ordinary follow-ups in Agent detail as one line of literal text and one line of
recorded message time. It has no author/sequence heading, receipt state or status
icon. Missing time is not replaced by the execution timestamp. Text that does not
fit the actual reading width can expand; attachment/annotation detail reuses the
Harness's existing user-message renderer only after expansion. It resolves a
managed image by its recorded attachment ID and decodes a thumbnail off the
main actor using the composer’s ImageIO loader. Thumbnails fit the available
width within 360 × 220 pt, preserve aspect ratio and open the original in the
same system Quick Look presentation as the composer. A legacy filename can
identify an image candidate when media metadata is absent or generic. Other
files, unavailable references and failed decodes retain the filename chip.
Collapsing the message retires the thumbnail task and preview.
`.steer` rows render only while their execution is running and become invisible
once it is no longer running
(completed, failed, interrupted or waiting for input), even though the model, wire
fields and retained input remain. Read-only inherited transcripts that reuse this
row style without an owning execution retain their input. They stay independent of
user-input/work visibility and split execution summaries in their native order
while running, without creating an execution or moving the input target.
Codex uses non-internal `follow-up` messages; Claude uses non-internal prompt
indices after zero within an exact turn. Pi/OpenCode use persisted ordinary-input
`followUp` identity, owned by their send boundary. Unknown native/imported input
identity and OpenCode child-session input stay hidden; Claude's unscoped inherited
transcript has no per-execution prompt index and is not guessed into follow-ups.
The window supplies locally captured input to the same transcript layout in
ordinary Agent and Report execution readers. The command-derived occurrence
ID joins the local and retained occurrences. The [live steer entrance](../../../../../design/reading.md#content-and-execution-identity)
reserves the measured height and submits the 18 pt travel and opacity to Core
Animation at the local capture time. A remounted row resumes that same 420 ms
interval. Expanding or collapsing selects the new content at its measured height
and crossfades the row for 180 ms. The normal composer owns pending, error and
unknown command receipts.

[ThreadDetailFrame.swift](Conversation/ThreadDetailFrame.swift) and shared typography retain reading insets and the centered column. [NativeReadingPageStack.swift](Conversation/NativeReadingPageStack.swift) owns retained page transitions, with host navigation described [here](../../Host/WindowNavigation/README.md).

[ThreadHistorySidebar.swift](Conversation/ThreadHistorySidebar.swift) presents the
conversation's turn index as horizontal marks centered vertically at the leading
edge. An ordinary single turn has no marks. Multiple entries, inherited history
or a history visit expose the index. Agent marks share a leading edge, a 2pt
height and a 10pt pitch. At rest they are 10pt long, with the selected run in
darker ink. Hover extends the pointed mark to 24pt and its three neighbors on
either side to 20, 16 and 13pt in order of distance. The hit areas and row
positions stay fixed. A margin narrower than 24pt scales all lengths together.
Pointer hover and keyboard navigation both open the title and answer preview.
The first pointer preview waits 350ms. Neighboring marks update the open preview immediately. Keyboard navigation shows the chosen preview immediately. Only pointer hover extends the marks. The mounted conversation exposes its route and selected row throughout a return from history to the current turn.
The answer wraps naturally to at most three lines, with the title and timestamp
remaining visible; shorter answers do not reserve unused lines.
Back restores focus to the current run's mark with the preview closed. The
next Up or Down press opens a preview. The mark and preview share
a cancellable 100ms pointer handoff, including the gap between them; leaving both,
unmounting or deactivating the scene retires pointer previews. The
viewport-bounded, independently scrollable index includes inherited history and
the current turn, without mounting historical bodies or parsing every answer.
Codex previews select the exact execution's last nonempty settled, non-error
assistant reply, matching the Agent reader, before clipping the excerpt. A
complete message does not require a completed execution: running/waiting turns
retain their latest settled reply, and failed/interrupted turns retain their
last readable reply. With no eligible reply the answer excerpt stays empty;
neither streaming/error text nor another execution supplies a fallback.
The shared `NativeScrollView` retains native viewport behavior with hidden TOC
indicators. Up/Down and Home/End move focus; Return/Space activates the focused
entry. One stable keyboard
responder survives entry recycling, and Escape retains the document Back action.
Accessible names include the ordinal and prompt, and the selected/current states
are exposed separately.
Selecting history uses the existing scoped document without a dedicated upper-left
Back button. Escape and the history close action restore the retained current scroll
position for completed or non-Agent reading; returning to a running Agent
execution resumes at the latest content bottom. TOC selection remains available.
This shared behavior applies to Codex, Claude, Pi and OpenCode, including
unavailable history documents. Thread history
switches vertically according to TOC order:
earlier targets enter from above, later targets from below, including history-to-history
replacement and return to the current document. Both pages travel one viewport
height with the same curve, with adjacent bounds on one plane and no dimming,
blur or shadow. In the Agent main panel, both carriers draw their own 22-point
rounded paper and border during travel. The fixed shell supplies the clipping
aperture, and resumes painting the paper and border at rest. The scroll insets
travel inside each carrier. Close, the history rail and the neighboring Sidecard
stay in place. The retained current
document keeps its enabled layout during travel and return preparation, so its
native scrollbar gutter cannot disappear and recenter the column. Only after it
is offscreen does its keyboard input gate disable it; hit testing and accessibility
remain gated throughout the history visit. History-to-history replacement never
reenables the hidden current document: its input gate distinguishes opening/return
from replacement even though both publish active motion. For opening and return, [NativeHistoryPageViewport](Conversation/NativeHistoryPageViewport.swift)
keeps each native document at viewport size and submits the two Y translations
together. A reversal samples their common edge. Cancellation removes the layer
animations and settles the pages before a replacement. The stack owns navigation
completion, while the document hosts publish content readiness and the measured
margin for the history rail. Departing history stays mounted only
for its transition; cancellation fences obsolete completion. Other page
stacks retain their default horizontal direction. New turns do not replace
an open historical execution;
removed destinations show the unavailable document and retain return navigation.
Super Thread's related execution uses the full conversation manifest and the
shared history rail. The selected row owns the body and the composer while the
report stays mounted. Ordinary Agent execution sidecards keep their
single-execution presentation. They omit the
decorative emoji and visible document title, use a compact 12pt timeline top inset,
and retain the resolved author, messages and execution actions. Full reading and
history pages retain their headings and standard insets after execution ends.
Active ordinary Agent executions (including waiting for input) omit the visible
title and emoji in current/history readers too; author and messages remain.
Heading admission matches the selected execution ID against catalog activity and
also reads that execution's Harness-projected `isActive` state. Either active
source keeps the heading absent until both settle; a newer execution's activity
cannot suppress a completed historical heading. A Report reader with no selected
manifest row yet keeps the heading absent during startup. Report's retained
reference reader observes `catalog.threads`; the `thread(id)` lookup cache is not
observable and cannot drive its envelope updates.
The footer stays absent while either catalog activity or the scoped Harness
content still reports execution running, since these subscriptions can update
independently.

The Sidecard-to-main handoff first folds the native Sidecard back to its launcher
while widening the main panel. After Core Animation completes the current fold
and the destination content is ready, `NativeReadingPageTiming` supplies the compositor
curve for the downward scroll to the latest execution. No absorption motion remains.
`NativeReadingContentHandoff` scopes a readiness callback to the exact execution;
`ThreadConversation` forwards it only through that row. Mounted production content
and readable errors acknowledge readiness with `nativeReadingContentReady()`;
placeholders do not. During handoff, `NativeReadingContentPreparation` additionally
waits for Markdown parsing and the content owner's `nativeReadingExecutionReady`
terminal state. Codex, Claude, Pi and OpenCode provide that state from their admitted
opaque content, independently of catalog completion. Running cached data cannot
release the handoff. Readable errors remain an alternate landing destination.
The Host retains the actual outgoing reader through preparation and travel, then
keeps the same incoming native host. This signal does not change reading destinations, scroll
following, data ownership or keyboard/accessibility focus.

A horizontal return requested during opening starts from the current AppKit
viewport geometry when matching native anchors are available. The anchors belong
to this stack's root and outer front viewport, outside the replaceable history
identity. They draw nothing, accept no input or accessibility focus, hold only
weak ownership links, and do not force layout or observe frames continuously. The close action first cancels the old generation, validates the same identity,
direction, window and viewport extent, then synchronously installs the measured
progress without animation. The existing preparation, curve, duration and final
navigation callback remain in place. Detached, mismatched or invalid geometry
keeps the previous model-based fallback. Vertical/history replacement, cancellation
and settled-page returns do not use this correction. This boundary accounts for
a model value being ahead of committed native geometry; it does not treat AppKit
bounds as proof of WindowServer pixels or assert that such lag caused a specific
historical failure. Agent and Report entry use panel presentation.

Horizontal non-panel progress is written synchronously from a per-stack display callback in
[NativeReadingPageFrames](Conversation/NativeReadingPageFrames.swift).


The display callback writes progress directly, without another task or timer
resume. The existing preparation sleep and the `ContinuousClock` origin taken
when preparation ends are unchanged; every sample uses actual elapsed time and
the same curve and duration. A native anchor attaches the clock only while a
window exists. It chooses that window's screen, or the main/first screen for an
offscreen window, and rebinds when the window or screen configuration changes.
This uses a screen display link so existing offscreen-window navigation can still
advance. Without a window, the request remains cancellable and produces no
frames. The anchor draws nothing, takes no input or accessibility focus, and is
separate from the two geometry anchors used for opening reversal.

Settle and retarget revoke both the route generation and the frame request;
native teardown revokes the request before a late preparation can arm it.
Stopping clears the callback and invalidates the link. The terminal sample stops
the driver before the existing navigation completion, while ordinary disappearance
still cancels without navigating. Parent preparation, committed-pose reversal,
panel travel and history replacement retain their existing owners. Display or
main-thread stalls can still delay presentation; this removes the independently
scheduled producer rather than promising every intermediate pose is displayed.

An external result request is the host route's entry document, so its Back and
Escape use that route's return action. It gains an internal history return only
after explicit TOC navigation. Each mounted row owns an independent content
handle, even when the retained current document and result render the same row;
closing one cannot revoke the other's content.

[ThreadReadingHeader.swift](Conversation/ThreadReadingHeader.swift) places the
mounted turn's resolved author under the title, beside the execution visibility
control. Agent detail has no user-message visibility toggle, including historical
and execution-card visits. Harness readers explicitly admit assistant replies and
execution records, plus errors (including error-level notices); general warnings
and input messages do not become work rows. Failed assistant messages and error
diagnostics without a later successful same-turn reply stay visible when work is
collapsed. Only an error explicitly attributed to a recoverable execution step,
before that turn's last settled reply with displayable text in a completed
execution, joins execution work; expanding work keeps the original row.
Independent error notices remain visible. Failed tools and reasoning
remain work, sharing visibility with successful execution records. Deferred reading
projections may retain failure payloads, but their presence does not authorize mounting
tool rows in Agent detail, even while work summaries are visible. Settled ordinary
assistant text stays readable while its execution is running/waiting. After
termination only the last non-error reply and an explicitly targeted message
remain ordinary content; intermediate replies join summary-only execution work. Lightweight Pi/OpenCode turn projections retain interim replies for explicit
message visits without a detail lease. A targeted OpenCode child reply retains
all its text parts without exposing sibling replies or tools. Child-session work keeps its ordered position among the parent execution’s rows and contributes to the same summaries. Independent child errors remain readable. An OpenCode assistant failure with no reply text
retains an independent failure-status message; a failed tool alone cannot create it. The same policy applies to live, completed, loaded
historical and inherited content across the four Harnesses. Empty filtered turns retain their execution status and result anchor; filtering
happens before grouping and rendering, so hidden events create no row gaps or scroll destinations. The
timeline's existing follow/pause, geometry-driven growth and jump-to-latest
behavior remains unchanged. Historical headings, previews and accessibility
labels use each row's execution title. The four Harnesses resolve it from the public `executionTitles`
map by exact execution identity. Missing names use the same row's first
user instruction, trimmed at its edges; blank or unavailable instructions use the
row's execution timestamp. This applies to new executions awaiting naming and
older executions without stored names. The fallback is a live reading projection:
later generated names replace it without persisting the instruction as a title. The current catalog title and other executions' instructions are never substituted. This also applies when main retains an older execution while the newest one
occupies a Sidecard. Thread title and emoji remain catalog metadata. The four Harnesses use the same
execution reader for ordinary Agent Threads. Narrow widths wrap the control and truncate the visible
author while preserving its complete accessible label, tooltip and text selection. For the selected running execution, work stays visible and its visibility control
is absent; completion restores the previous visibility behavior. Historical and
result visits compare their own execution identity with the running execution. The author comes from the actual Harness-rendered body, including runtime model
overrides; manifests cannot invent it. Completion time, duration and usage remain
in the footer. Inherited transcripts containing several turns retain each turn's
author locally. Its keyboard events pass through `NSApplication` so Escape reaches the same
current-event/window arbitration as application input. Return selects a history
row before its travel completes; the replay waits for that visit's existing
interaction-ready state before sending the next Escape.

Remote Markdown images use URLSession HTTP caching and revalidation, with no process-wide URL-only body cache. New document loads therefore honor `Cache-Control: no-store`; mounted images retain their current raster. The streamed 24 MiB body limit and decoded pixel limit remain enforced.

## Cards, composer and forms

The editor can report printable and delete key-downs to its owner after composer shortcuts have had a chance to consume them. Only the active Chief Bar opts into [typing feedback](../../Host/MokuScene/README.md#dock-and-composer).

The native composer applies a focus request once to its attached AppKit
editor when editing is available. That window owns its first responder and
keeps its current key and activation state. Focus changes reported by AppKit
are observations. Moving focus elsewhere leaves it there until a new request
or native interaction.

Shared Harness card components keep task identity, usage, plan and extension layout consistent.
The identity title uses one measured line in every state, including while
running and before the first reply. Long titles truncate at the tail; the full
current title remains in help and the accessibility label. One line stays
reserved under vertical compression, with no second-line title space. A generated
title replacing a prompt cannot change the title seat's height. Card footprints
and independent state/model/runtime rows retain their existing contracts.
In Dark appearance, Agent and Super cards use white titles (#FFFFFF), near-white
excerpts (#FAF6F8) and model names (#F4EFF3). Effort, reference counts, time,
tokens and steer text use a quieter near-white (#EEE8ED). Fast effort and its bolt
retain the Harness accent blended toward title ink; ordinary effort uses metadata
ink in either appearance. Git uses title ink for the changed-file
count, body ink for filenames, blue-gray for HEAD, directories, the unit and
zero deltas, and green/red for additions/deletions. In Light appearance, the
Agent model and activity use opaque body ink, metadata uses secondary ink, and
fast effort uses the same Harness-accent blend. Super Thread cards
share the Agent title's raster-scaled font, secondary ink for update time and
body ink for the introduction in Light appearance. The running clock
pulses its colon between 94% and full opacity. A stale Git observation carries
a stale label at full text contrast. The dark inks are fixed sRGB values across
backdrops, so a brighter surface behind the glass reduces their contrast.

The execution excerpt uses the remaining identity-cell height after metadata,
steer and expanded recent-tool rows, with native tail truncation under compression.
There is no fixed five/eight-line execution limit; larger cells admit more whole
lines and short replies keep their natural height. Extension cells retain their
own space. Excerpt reveal layers use the same height proposal as settled text,
including when the card resizes; Report descriptions keep their explicit three-line
limit. The bounded source preview and streaming batch policy remain unchanged.
`HarnessThreadCard` and the Overview semantic boundary supply
`threadCardUsesFlatMaterials`: terminal badges and provider badges without an
emoji use static palette fills, and the in-progress plan row uses a soft green
fill without a glass container or effect. The in-progress plan marker, completed
plan check and running tool indicator use the green work status color. The 44pt
badge shows a 22pt resting Noto emoji, or the conversation glyph while the emoji
is unavailable. The Overview Agent card surface supplies
`agentThreadEmojiUsesLiquidGlass` to its Harness renderer. The default provider
badge draws the emoji over a separate clear glass circle with the same
emoji-derived tint strength as a selected left tag. Its native glass edge
highlight remains visible without a separate stroke or edge mask. Agent and
Super Thread cards draw the same bundled [Noto foreground](Cards/NotoThreadBadge.swift)
for a supported emoji. Until that still is decoded, the badge keeps the system
emoji in the same 44pt seat; a missing or corrupt sequence retains it.
Completion adds an adaptive green glass tint and a green check mark. Status
precedence comes from the execution and background-work projection. Reduce
Transparency uses opaque fills for both the outer card and the emoji circle,
blending the emoji tint into the ordinary circle and retaining the green
completion fill. A missing emoji and the archive glyph keep a neutral badge.
The isolated Overview benchmark can
select the flat emoji backdrop at launch.
Agent and Report cards share its upper-right placement and title clearance.
Report metadata selects the displayed emoji’s glass tint. Agent terminal marks reflect their execution status.
The badge is status content with an accessible label and tooltip. When the Host
supplies `threadCardArchiveAction`, it becomes a 44pt independent archive button:
card hover or keyboard focus replaces the badge ink with a close icon on the same circle, with a localized
archive label and tooltip. Pending requests disable the button; Return is consumed
by it rather than opening the surrounding card. No Send or message callback is
provided. Other card activation stays with the surrounding host. Empty plans
render no section.
The shared controls keep their original materials outside a card; this internal
renderer policy is not a preference and does not identify plugins by name.
Harness projections supply the adaptive provider color used for the lit dots.

The Git extension is omitted before composition when both known line totals are
zero, regardless of changed files or HEAD. It contributes no placement, footprint
or structural key, so the remaining extensions determine the complete card size.
Either positive total retains the extension. Unknown/failed totals keep their
existing changed-file/error presentation.
The Git extension renders signed numeric line counts only when both totals are
known. A single neutral label explains unknown, limit, timeout or unavailable
statistics; a separate stale label identifies retained observations. These states
retain the file count and branch without changing extension order. The extension
is read-only metadata with no dedicated diff action or button accessibility role.
Recent-file observations use the same Git cell with a compact summary and up to
three rows. JetBrains Mono presents each file name, its parent directory and
right-aligned signed counts. Truncation preserves the filename suffix and the
end of a long directory, while help and accessibility retain the complete path.

For standard cards, equally ranked layouts favor Todo's upper row before the
structural-key tie break, independently of Git visibility. With Todo and Git
in the right column of a two-column card, newly appearing derived work or a
permission prompt takes the lower-left cell. Todo and Git retain their cells
through content updates and removal, without storing presentation history.
Size contracts and geometry ranking still take precedence; a tall question or
a one-column viewport can require a different footprint.

Ordinary threads proven by their Harness overview projection to have no inherited
history and at most one execution show a compact two-line initial-response body
until an eligible agent excerpt exists. Public execution facts take precedence
over pending input; absent execution facts remain neutral. Prompt/title/error
fallbacks remain available to search and later executions, but cannot become a
first-response body. Plans, tools and real interaction controls retain their
existing placement and eligibility. The local body suppresses the automatic top
status label without changing the global status contract or card structure key.

Only the submitting dot pulses (opacity only, 2.4 seconds per cycle); viewport,
window and host animation gates pause it. A mounted initial body gives way immediately to real content with a single 120ms
opacity entrance; remounts and later excerpt revisions keep the existing policy.

Composer state and submitted revision belong to the workspace. Attachment upload, file selection and send receipts are shared by the Dock and conversation surfaces. The Host’s `NativeMokuComposerInput` composes the shared text input, attachment chips and host file picker for the Dock; PluginUI owns those primitives and draft persistence. The device picker sets the initial directory on each presentation from the supplied native working directory or, when the path is empty, the system's user-domain Desktop URL. Harness and Moku interaction owners compose `InteractionQuestionField` with their own validation, submission and cancellation controls, sending through injected actions rather than bypassing Runtime admission.

The device open panel reserves the draft import while it is open. Cancelling
releases the reservation without staging files. Confirmed selections join the
same draft validation, pending-chip, preview and staging path as drop and host
file imports. The file values retain their macOS selection grants through preview
and upload. The desktop client streams local file contents to the connected
runtime under the existing client attachment lease.

Ready image thumbnails open the existing system Quick Look presentation using
managed absolute file URLs, with all ready images in the strip available for
navigation. Preview and remove are sibling buttons; pending images remain
non-previewable until staging supplies the original. Removing the selected
image, consuming the strip or unmounting it clears the preview selection. Preview
never stages, sends, discards or takes ownership of attachment files.

The shared attachment strip updates its content and horizontal viewport height
together. Removing the last 56pt image beside 28pt directory/file chips must not
animate the content stack independently of the shorter scroll clip; that briefly
cuts off the surviving chips. Attachment status/type changes use the same atomic
layout update. The surrounding Dock retains its own shell transitions.

Moku opts into `NativeComposerDraft.submit(optimisticallyClear:)`. Before
dispatch, persistent drafts atomically save the submitted text, directory
references and ready chips under a send ID alongside a fresh editable draft.
Acceptance consumes that ID. Rejection prepends the failed text to the latest
draft with a blank line and restores its chips. Selecting the same directory
in the next draft gives that draft its own reference. A reopened owner can
check the original receipt when the send lock is free. A prior command blocking
a different draft cannot claim that draft, even when both messages have the
same text. Local recovery is available when there is no retained receipt.
Storage errors belong to the failed write and clear when persistence succeeds.
If saving the handoff fails before dispatch, Send leaves the editor's input
and the saved revision intact and shows the device save warning. A send already
in progress reports its own operation warning.
Resolving a tracked handoff saves a cleanup ID atomically with the successor.
Cleanup can finish after reopening, even if the journal already released the
receipt. Querying a historical phase never submits input. An existing fork with
unsent input keeps its protected receipt until the user decides what to keep. A writer that loses a revision conflict keeps its unsaved
buffer and an error until it reopens the durable draft. Its stale revision
cannot overwrite the winning draft or prevent that draft from consuming a send.

A mounted editor receives these changes synchronously on the main actor.
Send and Return capture only committed input. While a failed send is being
restored during composition, the input method keeps its marked range. The
draft saves the recovered prefix and the composing text, then installs the
prefix and adjusts the native selection when composition finishes. The saved
draft records the identity of its last body edit. A second editor that only
changes directory or attachment chips keeps the inherited body identity. The
first editor can then commit its candidate once alongside those chips. If the
second editor replaces the body, even with identical text, its edit survives
as a separate paragraph above the committed candidate. Rejection also restores
the submitted text above both edits. The caret stays with the committed text. A held
Return or double-click cannot retry the previous send. Each native editor keeps
its own undo history. Normal typing, equal text updates and selection changes
retain AppKit’s edit groups. Replacing the editing buffer retires its old
range-based actions. When a rejected send restores a prefix ahead of the
focused editor’s typed successor, Undo removes that successor as one edit and
Redo restores its text and selection. Other composer callers
retain receipt-time clearing.

Attachment paste shortcuts bind to the exact mounted native composer through a
shared editor identity. Common window ancestry and overlapping geometry cannot
authorize a retained/covered composer to paste into its draft. Provider decoding
and staging keep the draft captured at paste admission. See the
[attachment ownership contract](../../../../../design/composer.md)
for draft and attachment ownership.

[Forms/PublicInteractionQuestionnaire.swift](Forms/PublicInteractionQuestionnaire.swift)
projects public form metadata consistently for the Dock and Reader fallback.
Visible defaults populate the editor; optional absence remains valid. Hidden
defaults participate in conditions without becoming steps, and inactive drafts
stay local. Core retains schema validation and native answer conversion.

For receipt-time clearing, accepted sends consume persisted attachments by chip and staged-file identity even when a successor has advanced the draft revision. Text and directory consumption retain their revision guard. Live successor drafts lose only the accepted chips; pending imports, previews and newer input remain untouched. Repeated consumption is a no-op, and readding the same file with a new identity is independent of the old receipt.

Each draft write publishes its ready staged-file IDs in the Core ownership
envelope together with its contents. A successful send releases its staging
reference only after this durable consumption succeeds. A persistence failure
keeps that reference; the runtime's independent Thread ownership protects
accepted files after the chip is consumed.

Native text bindings compare UTF-16 code units so canonically equivalent Unicode replacements remain real draft edits.
`NativeComposerTextInput.onEditorHold` opts the Overview editor into an
[AppKit hold](Composer/NativeComposerHoldGesture.swift). It recognizes on
release after half a second within the visible editor and within three points
of the press. Movement beyond that distance fails the gesture immediately,
even after half a second, handing the press back to native selection tracking.
Short clicks also return to AppKit. Modified clicks, multiple clicks and
marked text retain native handling from the start. The hold action leaves
the editing buffer and selected range in place.

`NativeComposerTextInput.preservesSelection` opts Moku into native selection
retention across temporary focus/availability suspension. It snapshots before
selection is disabled, restores after selection is enabled, and reveals the
restored range in the multiline viewport. It restores only against identical
UTF-16 text; changed text uses an insertion point at the end. Marked text is
never snapshotted or replaced by this suspension path. Explicit selection
requests retain priority, and restoration does not request focus. The Host
retains a text-associated initial selection for full Dock editor remounts.
No mounted UI/IME correctness replay is configured in this source tree.

`NativeComposerTextInput` uses the
shared [NativeCaretTextView](Composer/NativeComposerCaret.swift) insertion effect. It uses a
rounded caret, sized to 25/24 of the text size plus one point, with its center
one point below AppKit's actual `drawInsertionPoint` rectangle. The top edge
sits half a point lower and the lower end reaches the descender without moving
glyphs. View coordinates are converted through AppKit to the backing layer's
coordinates before placement, so a flipped or scaled text view does not
displace the mark. The 2.6-point core is white in Chief's dark composer and
uses the adaptive label color in Settings. Both use a warm-yellow upper halo
and cool-blue lower halo. Ordinary composers keep the native caret. Empty
emphasized composers leave three points between the insertion origin and
placeholder text.
The halo preserves the approved study’s blurred 16-point warm and 14-point cool
ellipses plus a 4.6-point gradient fringe. Halo widths and blur radii scale from
the study’s 25-point core to the editor’s actual caret height. The transparent glow image is rendered
once per caret height/backing scale and its opacity is animated by Core Animation;
no per-frame SwiftUI rendering or timer is needed. Emphasized editors place their
existing padding inside the native text viewport, preserving glyph positions while
leaving room for the glow before native scroll clipping.
On its first paint with an empty selection, the focused composer can place
the mark at AppKit's insertion rectangle before the first on-phase blink
callback. Subsequent native callbacks track the insertion point.
The core breathes at 20–100% opacity while both halos fade fully.
Core Animation breathes over 2.4 seconds; native blink callbacks do not hide it
or restart the cycle. Same-line movement interpolates over 120ms from the current
presentation; repainting an unchanged rectangle does not restart movement.

Marked text uses the native caret, and line changes bypass interpolation. Selection,
loss of focus, hidden windows and detachment release the layer and its animations.
Text, scroll clipping, selection and input-method ownership remain native.

Clipboard file/image paste reserves the draft synchronously before any item-provider decoding. The same draft-owned preparation lasts through attachment validation and staging, including oversized batches; Return and toolbar sends remain blocked until that operation resolves. Retired preparation cannot mutate a cleared or disposed draft. Clipboard TIFF preparation precedes attachment admission. Invalid TIFF does not
consume a slot or fall through to generic image-file import; accompanying text
remains available. Every published or persisted draft stays within the 20-file
limit, including while policy discovery, image preparation or staging is pending.
The draft and send button reject submission during the entire import. A successful
clear retires the import active when clearing began, including chips published
before the clear receipt arrives. Later imports and edits survive; obsolete
results are discarded without changing the new import's status or error.

Settings Harness editors share the native select, row/group, defaults toggle and
CLI status components. CLI status accepts an optional action in the shared notice
row so a Harness can expose refresh without building a separate status layout.
`nativeSettingsFormPage` scopes the system popup, rounded fields, switches,
popover help and bezel-bordered NSTextView presentation to Settings. Other
surfaces keep their existing control presentation. The adapters preserve field
activation, native composition/Undo and semantic interaction registrations;
Harnesses remain responsible for available options and dependent selections.

## Motion and materials

The timeline’s “Jump to latest” button uses the same native regular interactive
Liquid Glass as other floating actions, with a downward arrow in a 42-point
circle. SwiftUI owns appearance and material adaptation. The button exposes its
localized accessibility label and help, native button semantics and the
`jumpLatest` reading action. Reduce Motion positions the document immediately.

[Thread-card numbers](Cards/ThreadCardMetrics.swift) retain positional cells from
right to left while usage changes. Changed digits enter from above and retire
below over 260ms, for both increasing and decreasing totals; clocks retain their
180ms opacity transition. Initial values mount settled, unchanged glyphs stay
still, and added/removed positions follow the formatted width (including compact
units). Retained positions change only glyph identity; card and usage-part
identity stay stable.
SwiftUI owns outgoing usage glyph lifetimes, including interrupted updates. The text
raster tier suppresses animation only when its scale changes; it must not clear
unrelated glyph-motion transactions. This number path retains the existing
always-animate policy.

[Runtime clocks](Cards/ThreadCardClock.swift) use the same SwiftUI numeric cells
as their glyph source and layout/baseline strut. A bounded immutable bitmap cache
shares digits and colons across cards, keyed by resolved ink, legibility and
display/text raster scales. Core Animation owns the 180ms digit and colon fades;
no per-frame SwiftUI text layout or additional clock timer is required. Initial
values mount settled, positions retain identity from the right, and stopping a
clock retires any colon fade. Style changes replace ink without replaying it.
The bitmap seat uses the native host's backing-pixel rounding rather than stretching
the 13.75pt logical cell. The cache retains at most four styles and 32 MiB, except
for one individually oversized zoom tier; no card or execution is retained.

The native overview retains offscreen cards and the overview behind a reading
page. `ThreadCardAnimationVisibility` reports their actual viewport/page visibility
independently of the card-decoration animation switch. A running duration suspends its
one-second task while that visibility is false or the scene is in the background;
on return it immediately samples wall time. Completed Agent cards use the same
visibility gate for a relative time label. The label uses the latest execution’s
finish timestamp once pending input and background work are clear. It wakes at
the next elapsed minute, hour or day boundary, with days as the largest unit.
A visible duration keeps ticking while card decorations are paused. Outside
the overview, omitting the visibility environment keeps the ordinary visible
behavior; an inactive but still visible window can continue showing elapsed time.
Derived-work scans, permission attention and running-tool spinners pause for
hidden/background cards or disabled host animations. Pausing does
not unmount the card or replace its controls, and restoring visibility resumes
the existing presentation.

Titles and excerpts use the same viewport/page and background visibility gate.
Hidden excerpts retain only their latest input and stop parsing, hold timers and
reveal masks; returning installs the latest preview directly, without replaying
hidden output. Their accessibility label still receives the latest authoritative,
bounded raw excerpt, including first content that replaces loading while hidden.
That semantic label does not report visual processing progress; the rendered
text remains frozen until return. Visible excerpts keep their 600-character
windows and 800ms hold policy. Their source buffer is not observed by SwiftUI:
only changed display or hold-schedule facts are published. A proven append beyond a full window reuses its
parsed preview; partial windows, rewrites, message replacement and transport-window
shifts keep the ordinary preview path. Each resumed buffer has a new session so
an obsolete reveal or hold cannot install a prior presentation.

The 280ms excerpt reveal moves two Core Animation gradient masks over the
actual previous and incoming text. Both receive the settled text’s height
proposal, truncation and raster tier. The Report collection uses the same
gradient profile on its 460ms cover exchange and mirrors it for backward
paging. The excerpt keeps its buffer and hold schedule across the reveal.
Appends to the current window and width changes use the same animation clock.

The title exchanges two text layers in 150ms beats. Core Animation schedules
their opacity, 4pt travel and 2pt blur on a common clock. The outgoing beat can
accept a newer incoming title. Updates during the incoming beat wait for the
next exchange. Hiding, backgrounding or detaching settles the latest title.
The card keeps its own accessibility label and text layout throughout the exchange.

Standard card extensions keep their controls mounted through a 220ms layer fade
and 16pt entrance from the adjoining cell edge. Retiring cells release input
and accessibility immediately. Reappearing cells redirect the same carrier from
its current presentation. The [motion contract](../../../../../design/motion.md)
describes Collection member opening and card removal. Native framework defaults
and external Report HTML/CSS remain renderer-owned.

Window visibility, detachment, cancellation and explicit pause are separate lifecycle controls. Reduce Transparency fallbacks, contrast and accessibility labels are independently owned by the relevant views. Plugins can render a custom [loading field](Design/NativeCloudLoading.swift) with a caller-supplied [palette](Design/NativeCloudField.swift). Zero intensity releases its drawing timeline, and the caller can pause its motion.

### Native Overview decorations

The 44pt badge uses a 22pt resting Noto image on ordinary Agent cards, individual
Super Thread cards, carousel pages and collection members. The running Agent
foreground plays the official loop at its per-sequence calibrated size. A
sequence without a Google animation moves the static image on a 2.1s cycle,
including 0.76s at rest. Map and time emoji turn, plants and flags sway from
their base, writing emoji trace a small diagonal and the other subgroups lift.
The glass, rim, title and status overlays retain their own geometry.

The [catalog and loader](Cards/NotoBadgeCatalog.swift) resolve the exact
resource spelling first, then a unique FE0F-free alias for the additional
accepted tag/report spellings. The requested sequence is never rewritten:
display, accessibility, identity and cache keys keep its original text. A shared
actor reads the JSON index, stills pack and animations pack only when each is
requested, off the main actor; a still-only surface never opens the animation
pack. Decoded stills share a bounded 4 MiB artwork cache. Admitted loops use a
16 MiB actor cache for decoded frames. Visible playing layers also retain their
own loop. Core Animation presents the original frame delays without a per-frame
SwiftUI update. Scrolling tag surfaces and retained Overview cards start the
still lookup only while their existing viewport visibility admits them; a hot
cache still renders immediately, and leaving the viewport cancels pending work.
The workspace and Demo window supply an AppKit occlusion check at cold lookup
admission, including when the SwiftUI visibility update has yet to arrive.
Stopping, Reduce Motion, a workspace pause, leaving the viewport, hiding or
occluding the window, and detachment cancel playback and leave the still.
Opening Overview, refreshing a catalog or updating a card body performs no pack
I/O, index decode or bitmap decode on the main actor.
[Resource inventory, sources and calibration](../../../../../scripts/noto-badges/README.md)

[NotoEmojiGlyph](Cards/NotoEmojiGlyph.swift) renders every other standalone UI
emoji: top tag chips, the left semantic and status rail, Agent conversation
headings and history pages, the execution-edge pull, cited execution rows and
coverless Super Thread covers. Its system text keeps the original font metrics
as layout and fallback; a decoded still replaces only its ink, without changing
the seat. Missing, unsupported or not-yet-decoded sequences therefore remain
system emoji and never reflow the surrounding control. Conversation and history
headings admit cold lookup and display counting when their emoji seat intersects
the vertical viewport. The live conversation also waits for its identity
handoff. These static surfaces never open or decode the loop pack.

Development builds write one OSLog `emoji_usage` notice per actual surface
state. Tag `displayed` events fire only after workspace, window and scroll
viewport admission; duplicate SwiftUI presentations share one visibility cycle,
so the first visible instance logs once, a hidden window logs none, and
re-presentation or an active-state change opens a new cycle. Badge `displayed`
events cover visible static and animated badges, including stopped, completed,
Super Thread and Reduce Motion states; `active` records whether the badge is
running. Badge playback and failure stay separate branches: `official_playing`
after an official loop is attached, `official_failed` when an indexed loop
cannot decode, and `micro_playing` when subgroup motion is attached. Heading,
Report related-execution and coverless-cover displays use `heading`,
`report_execution` and `report_cover`; they follow the reading page, row
viewport, carousel page and window exposure. Resting, hidden, occluded or
Reduce Motion badges log no playback.

Fields are `surface`, `branch`, `emoji`, scalar `points`, `subgroup` and
`active`. The [logger](../../Core/DevDiagnostics.swift) accepts only exact
sequences from the pinned Thread and semantic tag emoji catalogs before it
formats any code points. It keeps the accepted presentation-selector spelling.
Subgroup spaces become `_`
so the fields stay tokenized. Non-development channels emit nothing. Inspect
or tally with:

```sh
/usr/bin/log show --predicate 'subsystem == "com.mokusei.native.dev.diagnostics" AND category == "emoji"' --style compact --last 24h

/usr/bin/log show --predicate 'subsystem == "com.mokusei.native.dev.diagnostics" AND category == "emoji"' --style compact --last 24h \
  | sed -nE 's/.*emoji_usage surface=([^ ]+) branch=([^ ]+) emoji=([^ ]+) points=([^ ]+) subgroup=([^ ]+) active=([^ ]+).*/\1 \2 \4/p' \
  | awk '{ n=split($3,a,","); key=""; for(i=1;i<=n;i++) if(a[i]!="U+FE0F") key=key (key==""?"":",") a[i]; if(key=="") key="-"; print $1, $2, key }' \
  | sort | uniq -c | sort -nr
```

The key column removes `U+FE0F`, matching the catalog's alias identity, so
equivalent spellings aggregate. `branch` keeps display and playback separate;
add `awk '$2 == "displayed"'` before the tally to count display only.

Overview renders its perforations behind active folder icons and Inbox or
semantic tag emoji. Tag and rail emoji use the bundled Noto still; folder icons
remain native, and status filters keep a static glyph without a ring. The glyph
stays still while only the dots animate. The chips use a transparent face and
the Overview accent. The chip owns its glass selection tint and red unread count.
[Tag activity](../../Host/Overview/README.md#tag-activity).

[NativeStatusSpinner](Design/NativeStatusSpinner.swift) supplies the production
Codex quarter-ring indicator. Core Animation owns its 800ms linear rotation;
resolved colors, line width and size retain the original geometry. Background
scenes, hidden/occluded windows and detachment stop rotation.
Resume rejoins the existing wall-clock phase. The decoration owns no input or
accessibility, and its native layer changes never publish a SwiftUI frame value.
See the [implementation and validation record](../../../../../design/motion.md)
for main-thread admission boundaries and remaining performance limits.

[NativeCardScan](Design/NativeCardScan.swift) moves the existing gradient through
Core Animation's 3.4-second linear cycle. Pausing retains its displayed position;
resuming aligns to the current wall-clock phase. It needs no application
per-frame callback. The existing scene and visibility gates stay
in the card, while native views exclude themselves from input and accessibility.

The production path uses the live Metal field. There are no baked loop
resources or playback rate-selection branches. No decoration/main-thread-hold
correctness replay is configured in this source tree. CPU, producer callbacks
and GPU submissions alone do not establish independent WindowServer motion
or physical frame pacing.

Fonts, icon licenses and attribution live under [Resources](Resources/). The package build plugin compiles the cloud field and the Chief Bar’s dispatch wave into separate Metal libraries in the UI resource bundle.

## Semantic Settings controls

[Forms/NativeSettingsInteractions.swift](Forms/NativeSettingsInteractions.swift)
provides a mounted-control registry, environment scope and owner leases. Explicit
field IDs opt controls into code-driven interaction. Selects and toggles call the
same bindings/change context as the UI; native textareas use NSTextInputClient and
existing delegates. A render refresh invalidates old handles after each action;
disabled and detached controls reject commands. The registry owns no settings
JSON mutation or persistence. Secret inputs remain outside this surface.

[Forms/NativeSettingsTextEditing.swift](Forms/NativeSettingsTextEditing.swift)
owns per-page text-composition tracking independently of automation. Shared and
Host textareas report their real NSTextInputClient lifecycle before editing
callbacks; single-line fields use notifications scoped to the page's window.
Each editor owns its composition entry, so ending or detaching one editor cannot
release another editor's save/close protection.

## Semantic reading controls

[Conversation/NativeReadingInteractions.swift](Conversation/NativeReadingInteractions.swift)
registers controls from the mounted conversation, with window-visit and owner
leases. Current and historical documents have separate scopes; hidden retained
pages remove their registrations. Actions invoke the original history, visibility,
load-earlier, jump-latest and disclosure callbacks. Timeline scroll commands use
its actual `ScrollPosition`, so normal geometry and navigation-chrome updates
remain the observation source. IDs encode opaque row identities, while handles
also fence descriptor changes and the next SwiftUI render after an operation.

Reading snapshots report the selected history destination, visible row window,
scroll geometry and disclosure values. Codex lazy rows and shared deferred
execution groups expose their actual resource loading/error/ready state; mounted
turns expose the rendered row count. The registry never writes Harness state or
submits work. It does not claim composer, sidecard, link or media
coverage. [The reading runner](../../../../../tools/native-interaction/README.md)
uses these observations for production-app chaos and replay.

Timeline offsets normalize `contentOffset.y` by `contentInsets.top` before
feeding `ScrollPosition`, retained history positions or relative scroll commands.
Snapshots keep the raw offset and inset alongside the normalized position so
replays can detect coordinate drift instead of accepting a finite but wrong value.

Talk citations and execution-result visits use the nested reader for current
and historical executions. The cited run keeps its identity through streaming,
completion and a successor. A citation starts at the document heading with
output following off. A result request locates the result after the body loads. Each Harness's typed detail rows supply visible
content/process semantics and mark final reply rows separately from reviews or
status messages. Once a body is loaded, its final reply (from its first text part,
or latest visible row/status when absent) mounts the result anchor; manifests do not claim
a content location. Running result visits enable the existing output following.
Upward user scrolling stops it immediately, and Jump to latest restores it.
Conversation timelines allow Jump to latest only while their execution is running
(including waiting for user input). Completed executions hide the button and its
reading action immediately, even when the scroll position has not changed or a
successor is running. This eligibility is separate from output following so final
content layout and result-anchor positioning keep their existing behavior.
Internal execution URLs are admitted by the shared Markdown parser but dispatched
only through an explicitly supplied typed execution callback. Chief messages use the same [inline TextKit capsule](Reading/NativeMarkdownLinkCapsule.swift) for web and execution links in both conversation directions and the compact Bar. [Message link parsing](Reading/NativeMessageText.swift) uses the shared Markdown source map for link syntax and preserves the surrounding prose. TextKit owns inline layout and selection. An attachment anchors the text selection when a drag starts on a capsule. Each capsule is a single accessible button with a globe for a web link or the Harness icon for an execution. Copying a selected web capsule preserves its address or label as text and its destination in rich text.
In Chief conversation history, TextKit measures the inline seat with the full
page. Each message creates its native capsule controls when it comes within one
viewport of the reader or accessibility requests its children in an enabled
reader. A disabled TextKit view declines focus and child accessibility requests. Admitted controls
remain with the mounted message, including during selection and scrolling.

Timeline anchors retain document coordinates through nested rows. If a requested
position is initially clamped because Markdown has not finished layout, content
growth retries that location until it is reachable or the user scrolls.

## Model and reasoning selection

`NativeSettingsOption.singleChoiceDefault` resolves a replacement when exactly
one option is enabled and differs from the selection. Disabled placeholders
and unavailable options do not participate. Enabled sentinel choices count as
choices. The owning form applies the result to the same draft it submits.

All Harness settings editors keep Provider, model and thinking/variant controls
in their primary layout. `NativeHarnessSettingsFields` puts permission mode,
Codex service tier and the default-configuration toggle under one initially
collapsed **Advanced options** disclosure. Pi execution snapshots have no
secondary controls and therefore no empty disclosure. Field drafts remain owned
by each Harness; collapse/expansion never saves, clears or replaces their values.
Harness editors propagate their `settingsFormPage` presentation to the shared
fields. Form pages rely on each row or resource notice for its own vertical
padding, with zero stack spacing between consecutive fields and between a
resource notice and its form group. The disclosure and group headers keep their
own padding.
Default mode retains its existing inheritance and explicit-toggle semantics.
Read-only inherited profiles keep the disclosure and resource retry available.
The host sets `nativeSettingsReadOnly`; the shared wrapper disables basic and
advanced value controls without disabling inspection. The host also rejects
value changes independently of the presentation state.
Harness model rows accept an optional `nativeSettingsModelLabel` from the host.
The Chief Agent settings tab supplies its localized model title.

`nativeSettingsRowVerticalPadding` allows its
12pt row rhythm independently of other Settings pages. Package clients can use
`nativeSettingsLocalAgentDetail` to opt into compact row metrics.
Provider labels and the disclosure title use the existing Chinese/English
localization catalogs and update with the interface locale; native provider IDs
remain exact. OpenCode has no Agent selector or description and uses build for
capability checks and writes. No Harness editor correctness replay is configured here.

[NativeModelSelector](Forms/NativeModelSelector.swift) uses the shared system
`NSPopUpButton` for models and reasoning in Settings (`nativeSettingsFormPage`)
and onboarding/role panels (`nativeSettingsCompactPresentation`). Default and
reset values remain explicit menu options; no slider or nested model menu is
mounted in those forms. AppKit owns menu rendering, focus, keyboard navigation,
cancellation and accessibility. The shared adapter preserves opaque option IDs,
disabled rows, row-label activation and discrete-change interaction registration.
The native controls expose their actual actions/bindings to semantic interaction;
no select-control correctness replay is configured here.

Embedded Thread editors retain the capsule and popover for Harness model choices.
The model list scrolls, marks the current choice, preserves disabled rows and supports arrows, Home/End, Page Up/Down,
type-ahead, Enter, Escape and Tab. The reasoning presentation shows a discrete
purple slider in the Harness's supplied option order. A single choice remains a
button; an unselected/default value does not paint a falsely selected slider knob.
An enabled empty-ID option supplies the reset action; the component never invents
a model default. An optional `ModelLink` opens the model list in the same popover.

Callers retain exact `JSONText` IDs, capability discovery, custom identifiers,
model-dependent draft updates, default mapping and persistence. Codex, Claude,
Pi's catalog-backed forms and OpenCode use this control; Pi's free-text native
configuration stays editable, and OpenCode variants use the list presentation
because variant names do not imply an intensity order. Other form controls are
independent. Existing Settings interaction IDs and discrete-change admission are
preserved. AppKit owns popover dismissal, native slider actions and accessibility;
capability changes, detachment and parent scrolling retire open popovers.
The anchor and content implement `NativeSettingsEscapeCancelling` so a document-level
Escape monitor can follow the responder chain and cancel the popover before
leaving the page, even when AppKit
addresses the key event to the anchor window.

Current Settings pages and compact configuration use `NativeSettingsSelect`.
The direct embedded-popover/slider components are separate from the current
Settings page/compact selectors. No Settings-control, Harness-form or full-page
Settings correctness replay is configured in this source tree.

## Compact configuration presentation

`nativeSettingsCompactPresentation` selects the presentation shared by onboarding
and Settings role panels for existing groups
and background-role configuration. `NativeSettingsReadiness` reports optional
readiness leases from mounted editors: no reporter is unknown; all reporters
must be ready. Each step owns its registry and unmounting removes the editor lease. Harness plugins report incomplete local model-dependent input, while the
Host separately reports resource availability. The parent consumes the current
step's readiness leases and rejects callbacks from departing pages. Settings and
onboarding share native field bindings, catalogs and persistence.

## Reading-panel presentation

The shared reading stack can present Agent and Report routes
as a bounded panel, using a source card frame where available. It retains the same route identity, explicit progress clock,
close/cancel lifecycle as page navigation. Panel
content remains reader-owned; Agent title/emoji can use the window-local identity
bridge described below while its outer frame expands. The final aperture admits the host's independent toolbar
outside the panel. The front layout includes a 76pt trailing toolbar seat so
native pointer input reaches those buttons; their labels expose a complete
42pt circular hit region. Other application pages and vertical history transitions
keep their existing presentation. `NativeReadingPanelGeometry` is the shared
viewport/margin contract for production and the standalone native fixture.

`nativeReadingPanelViewport()` reserves an inner frame of 8pt horizontally,
48pt above and 22pt below by default. Report panels opt into
`topInset: 8, balancedVerticalInsets: true`, reserving 8pt at both ends. The main
Agent panel uses `nativeThreadReadingViewport` with 22pt of vertical clearance. The
live execution Sidecard also uses a 22pt top inset. The Sidecard has no Close control of its own.
The Agent reader and the related-execution reader in a Report overlay
the TOC on the page stack. The timeline reports the actual leading edge of its
centered column. Within that margin each mark has a hit target up to 24pt wide
and one row high, inset up to 4pt from the viewport edge. The index keeps 64pt
of vertical clearance. Its appearance leaves line wrapping and scrollbar
placement unchanged. The column uses the timeline's normal 18pt or 32pt
horizontal insets and its 744pt width limit. In the main panel, the fixed Close
button requires 46pt from the panel edge, including the 8pt viewport inset.
Preparation, loading, errors and live content honor this clearance on both sides.
The main timeline measures its column width and leading edge outside the scroll
view. At a fixed panel size a short reply, a scrollable reply and a historical
reply use the same column, including with macOS scroll bars set to Always.
Current and historical Agent documents use 12pt of scrollable padding at each end, without
additional vertical padding around the conversation viewport. This keeps the
Close clearance while expanding the readable area at every window width;
timeline page capacity uses the same document padding. The sibling Moku input
keeps its existing host layout. The entire viewport
sits inside this frame, so persistent and
overlay indicators, their hit regions and both scroll limits clear the rounded
edge. The default top clears Close's complete 14pt inset + 32pt hit region,
including when an overlay scroller expands on hover. The main Agent document's
leading margin clears Close with the smaller top inset.
Close remains anchored to the outer
panel. The frame reduces available
content width by only 16pt; native gutter ownership remains as described above.
Report uses its compact host inset without rewriting document layout, overflow or
external webpage/frame styles. Panel chrome uses the application canvas color;
an authored Report background remains inside its viewport.
Nonpanel application pages and Browser
Sidecards keep their existing frames; no DOM style or scroll-offset translation
is added. Readers derive their available width/height from the inset viewport.

### Thread document spacing

`HarnessMessageTimeline` uses one base vertical document inset for both ends, including
history/unavailable pages and execution presentations. The inset selection uses
explicit `contentTopInset` (12pt for Agent detail and execution), otherwise
94pt under reading navigation, or 24/28/44pt for widths >=1024 / <=540 / between.
Despite its name, the explicit top override applies to both document edges.
The Super Thread related execution adds 20pt at the top and the reading panel's
22pt bottom clearance at the bottom, inside the document. The timeline measures
the full scrollable height, including these insets, for edge gestures and following
new content. Streaming Markdown page capacity subtracts the document's actual
top and bottom insets from the current viewport height.

Measure spacing from the **layout bounds**, not emoji/font ink: at scroll start,
from the viewport top to the first document element (normally the heading emoji);
at scroll end, from the final element (including completion/status/usage) to the
viewport bottom. Zero-height scroll anchors add no trailing pixel. The final
turn row has no trailing inter-row gap, including while active; footer separation
belongs inside the document. The cat empty state's own vertical inset is 48pt
on both sides. Other supplied empty/error/loading views keep their own content
layout and receive the same outer document inset.

The main Agent panel has fixed viewport chrome of 22pt above and below, with
no additional page-stack inset around its main conversation. Together with the
12pt document inset, this gives 34pt from either outer panel edge to the
corresponding document boundary at its scroll limit. Title/emoji and author spacing belong inside the document. Close stays at its
14pt panel inset, clear of the document and the TOC marks throughout
scrolling, history navigation, resizing and Sidecard layout changes.
Short documents remain top aligned;
unused viewport height below them is not padding and is not forcibly filled or
centered. At an explicit result/message visit the targeted scroll position can
start mid-document; these distances describe the document's two scroll limits.

This spacing change leaves placeholder delay, content acquisition and cache
ownership unchanged. The upper-left reading close button retains its fixed
panel position. The lightweight opening heading and live reader share the main
Agent's 22/22pt viewport, preserving measured title/emoji handoff geometry.
Content-reveal readiness, Moku input/Sidecard admission and their existing
three-stage timing remain unchanged. The live execution Sidecard also uses
22pt viewport chrome and no page-stack inset; its 12pt scrollable document
inset gives the same 34pt boundary at each scroll limit. Its horizontal insets,
scrolling, launcher and dismissal ownership remain unchanged. Report uses the
balanced viewport argument with an 8pt top inset; its related-execution reader
retains its own page-stack spacing.

The [mounted related-execution replay](../../../../../demos/execution-overscroll/README.md#super-thread-关联执行回放)
measures its scrollable bottom clearance.

The later live Sidecard alignment was reviewed against the source geometry and
checked with Swift parsing and lint; its rendered scroll limits and interactions
have not been visually accepted in a running application.

Report balances the **card-to-WebKit viewport** distance at 8pt on each end,
including both document scroll limits. Its webpage background begins and ends
at these viewport boundaries, and WebKit's scrollbar stays inside that viewport;
no overlay masks or indicator-hiding rules are added. Short reports retain
WebKit's normal document/viewport sizing. Window resize and theme changes do not
introduce another inset. The webpage's own padding, the existing HTML safe-area
contract (including the 60pt panel top clearance), CSS, zoom and authored
backgrounds remain independent and unchanged: the first and last text glyphs
need not be equidistant from the card edge. Close overlays the upper-left
document with an opaque canvas backing; its
32pt circular hit region and 14pt placement remain unchanged. Only that target
intercepts document input; the backing adds no hit area. The existing panel
clip and inset contain the viewport at its rounded edges without adding a mask
over the document or its scrollbar. This reduces the dark shell padding shown
in the supplied screenshot without rewriting its report.

No mounted Report-return correctness replay is configured in this source tree.

Hosts interrupting motion for recovery can request `cancelAll(finishingClose: true)`
to complete an accepted return for its current visit. Default cancellation still
preserves the page, and recovery never revives a previously cancelled return.

`nativeReadingEscape` shares the conversation reader’s native viewport-scoped
Escape owner. It rejects events owned by editing/IME, menus or
sibling surfaces. HTML panels keep their isolated trusted DOM key boundary.

The shared stack's optional `onPanelOutsideClick` installs a separate native
backdrop beneath the front controls, outside the panel rectangle. It consumes a
completed blank-margin click without forwarding it to Overview; panel whitespace
and Sidecard dividers are excluded. Motion and covering interactions disable the
callback. Hosts supply the existing route Close action, preserving application
return ownership. Native sheets/popovers keep priority over backdrop dismissal.
Panel chrome can use `nativeReadingEscape` alongside HTML: the native fallback
leaves a WebKit responder to its trusted DOM handler and respects inherited
disabled state, native sheets and visible child windows.

Thread opening starts data-only prefetch outside the deferred front. Ordinary
Agent card entries then preload the primary reader after native animation-start
delivery, while drawing and secondary admission wait for arrival. Codex reuses
successfully admitted immutable state by complete opaque input, with a bounded
actor cache; new input cannot select an older revision. Read-only Markdown
TextKit views disable Writing Tools while retaining native selection, copy and
links. No reader/view or scroll state is cached. See the
[loading contract](../../../../../design/reading.md)
for paired observations, variability and manual coverage limits.

### Agent Thread admission and motion

Agent Overview cards register window-local title/emoji anchors through
`NativeThreadIdentityRegistry`. An ordinary card-open copies their text,
displayed emoji still and geometry into one route visit. Capturing the still
keeps the compositor ink on the source card's Noto artwork even if the shared
cache evicts it during travel. Before travel, the workspace prepares its sidecard
geometry and a row-free `ThreadConversation` using the same heading layout.
The main Agent reader centers the bounded reading column in the full viewport
throughout loading and history navigation. A real sidecard open/close resizes that viewport and
recenters the entire column normally; it does not start another identity flight.
Do not lock the reading origin to the panel's left edge to prevent this reflow:
that breaks wide-window composition. Loading and loaded headings use the same
layout at a given viewport size.
The primary Harness reader may preload after native travel begins; sidecard
bodies remain deferred until arrival. The compositor animates
native title/emoji ink to that measured destination with the panel's own curve
and duration. The flight rasterizes the same SwiftUI heading leaves at their
measured destination size and in the reader's environment. This preserves native
font fallback, glyph baselines, tracking and two-line truncation at handoff;
matching layout anchors alone does not align `CATextLayer` ink with SwiftUI `Text`.
Opening waits for both native heading anchors, coalesces their publication, then
resolves the current native layout before freezing their actual geometry; it does
not use a trailing 48ms debounce. The panel's completion and visible host admit the title handoff. If reserving an
execution column shifts the live heading horizontally, the compositor continues
from its presented position to the measured reader anchors before handing
painting to the live heading. The bridge never retains
card/reader/plugin instances; replacement and close retire its layers. Direct result
navigation and entries without a visible source card retain their ordinary entry.
See the [reading admission contract](../../../../../design/reading.md).

Closing an Agent panel to a visible card takes 420ms. The complete reader fades
over the first 80%; scaling and shell travel reach the source card at 86%.
The shell stays opaque until arrival, then crossfades to the refreshed Overview
through the final 14%. This final handoff owns transition completion so the
carrier cannot disappear before reaching the card. Closing has no independent
title/emoji travel. `NativeReadingPanelReturn` owns these phases for both Agent
and Report; nested history keeps its existing motion policy. The panel Close
appears only after
reader admission and fades before return; its position and hit region remain
owned by the production upper-left control.

The main Agent workspace opts into `nativeThreadUsesLoadingSkeleton`. Scoped
loading uses the shared `NativeThreadLoadingSkeleton` after its 180ms grace
period. Parsed Markdown mounts as a complete document; execution summaries and
the terminal footer use their ordinary SwiftUI layout. The panel host alone
controls first paint during primary travel. Running execution positioning and
later streaming updates retain their own scroll and rendering policies. A
completed execution promoted from a Sidecard still acknowledges destination
content readiness before the retained source retires.

Initial conversation admission uses a full-reader leaf placeholder until its entry
request is consumed. It must not use the surface placeholder: with an identity
visit, that placeholder builds `NativeThreadOpeningContent`, itself a conversation,
causing recursive mounting before the initial `onChange` can run. The outer
surface retains title/emoji loading presentation; the internal admission gate
remains a leaf. The production thread-panel fixture above exercises this path.

### Width-driven Markdown layout

`NativeMarkdownColumn` measures document/list blocks at the supplied reading
width with unconstrained height. It retains at most four width proposals in
SwiftUI's layout cache, clearing them when the layout/subviews change; measurement
and placement share those results. List markers, quote rules and footnote numbers
use a fixed leading slot, so horizontal flexibility negotiation does not probe
their paragraph at one-point width. SwiftUI owns right-to-left mirroring.

Completed replies use the width-driven column in both the main timeline and
Super Thread's related-execution reader. For long documents,
[reading sections](Reading/NativeMarkdownReadingSections.swift) reserve
offscreen space from the block metrics at the actual reading width. Approaching
a section mounts its blocks once for the visit. Reversing direction keeps those
views, their measured heights and their native selections. Reading more of a
document can therefore increase the number of mounted views. Short replies and
documents with footnotes mount all top-level blocks. Tables handle row admission
within the block and keep footnote return anchors available.
See the [Markdown layout contract](../../../../../design/markdown.md) for the
section sizes and streaming boundary.

The [local related-execution replay](../../../../../tools/e2e/README.md#super-thread-reading-regression)
checks scroll direction changes, native selection and resize. Image failure
hints use the native text view's tooltip and accessibility help.

Markdown publishes the complete parsed document and acknowledges its token in
the same update. A newer revision supersedes pending parse results, including
when the replacement is empty; disappearance cancels the worker.

There is no additional cross-visit attributed-string or native-view cache.
Existing immutable parse/content caches and layout-local measurements retain their
own lifetimes; every reader owns fresh native text, callbacks and selection.

The outer native reading panel and Agent completion-handoff reader accept the
workspace's finite width/height proposals directly. Their dimensions belong to
the workspace, not the hosted document; AppKit must not traverse all native text
descendants to infer another viewport size. Unspecified/unbounded proposals still
use the default fitting path. The panel's manually framed `NSHostingView` disables
content-derived sizing constraints, matching the retained handoff seats.
Content layout, selection, scroll position and compositor travel remain owned by
their existing implementations. See the [reader layout contract](../../../../../design/reading.md).

Report uses `NativeReadingAuxiliaryBackKey` to offer an opened referenced
execution's Back action to the outer reading workspace. Its default reference
list adds no Back step, even while pending admission or explicitly reopened.
The preference carries a stable identity and a main-actor callback; equality
ignores closure allocation so ordinary redraws cannot republish a fresh
navigation action. Folding the card
removes the preference. The Host keeps Close and browser-first cancellation.

Agent and Report use `NativeSidecardWorkspaceGeometry` for the 16pt gap and
the vertical stack below 760pt. [NativeSidecardFold](Conversation/NativeSidecardFold.swift)
hosts each destination-sized document inside a movable native seat. Core
Animation moves the seat, changes its opacity and opens its rounded mask
from the measured launcher. Hit testing and native frame probes read that
presentation aperture on demand. Input, reversals and Report return preparation
evaluate the submitted tracks at the current monotonic media time. This includes
the opacity ramp and rounded mask when a fold resumes after a busy main thread.
The fold and the Agent main column translate each hit-test point into the
document's current AppKit frame. AppKit can repeat this query during window
layout. The frame stays fixed across those queries. Incoming pointer events
align the responder's coordinates before it handles the event, including a
drag or release already captured by a control.
Window resize and divider drag fit the panes directly.

The fold and the main column share a 380ms cubic Bézier `(0.22, 1, 0.36, 1)`.
The [Agent main shell](Conversation/NativeSidecardMainSurface.swift) animates
its bounds and the retained document’s horizontal center. The Report shell
animates its bounds. A display link fits the retained WebKit viewport to the
shell track for the upcoming frame during column travel, so responsive CSS
reevaluates at intermediate widths. Pointer events synchronize the live viewport
to the event-time shell before dispatch. Window hit tests only read that viewport.
The Agent native-content gate uses the same
duration. See the [reading layout contract](../../../../../design/reading.md).

Report’s linked Browser opens from its launcher and fades in place on dismissal.
Its shell is mounted before the first URL, so first opening, switching and
reopening all follow the Report’s active selection.

The production opening paths share these owners:

| Sidecard | Entry paths | Opening owner |
| --- | --- | --- |
| Agent Execution | Launcher, initial active execution, correlated send reveal | Host selection snapshot → shared fold |
| Agent Browser | Launcher, plugin URL intent | Host selection snapshot → shared fold |
| Report related executions | Readiness admission, launcher, switch from Browser; list/execution width changes | Report active selection → shared fold |
| Report linked Browser | HTML main-frame HTTP(S) link, new-window HTTP(S) GET, retained launcher, switch from references | Report active selection → shared fold |

All four use fixed destination-size native content, the same launcher-to-panel
aperture/offset and opening opacity ramp, including narrow stacked layouts and
retained widths. Agent drag disables travel; Report Browser
drag does likewise. Report references have no divider.
`NativeApplicationHTMLSurface` routes both HTML link entry points to the native
workspace; no application-owned CSS/JavaScript sidecard opener exists.
`BrowserViewport` keeps WebKit inside its representable, inheriting that shell's
mask and motion rather than adding another webpage transition.

Content admission is separate: Agent Browser suppresses its native page while the 380ms selection gate is active; Report
waits for current HTML readiness plus 200ms.
Those existing gates, document loading, Browser loading
and annotation indicators, 220ms Report navigation retraction, the resident Dock's
420ms Overview fold and the sequential 380ms fold / 420ms execution scroll retain
their own sequencing policies. External pages keep their
authored animations. No web content, native suppression, focus, media or navigation
policy is changed to force content to appear before it is ready.

The [mounted Report replay](../../../../../demos/moku-panel-transition/README.md#report-sidecard-folds)
exercises a wide workspace, the first Browser link, the moving divider and a
rapid reversal initiated after a main-thread hold. It measures the outside
edge of the sidecard in the window recording. Stacked layouts and system-wide
pointer routing require separate visual coverage.

Report commits its initial folded layout through `NativeReadingEntranceStage`
after primary reading travel. Document and execution readiness govern content
and input admission. `NativeApplicationHTMLReadinessKey` carries the
current source, thread, WebKit view generation and main-frame readiness.
`NativeReportSidecardPresentation` waits for both gates, then 200ms, before
admitting the latest pending selection. Report references and Browser share
that single selection; closing or switching cannot revive a replaced card.
A new HTML revision cancels admission still waiting on the old revision.
Once admitted, the same WebKit view can finish a revision reload with the
current card and its input owner in place. Coverage and departure retire admission.
Folding retains the selected execution reader, with hit testing and accessibility
excluded until reopening. Returning from an execution restores the reference
list; the next Escape folds it and returns focus to its launcher.
`NativeReadingAuxiliaryToolbarKey` contributes the Report launcher to the host's
reserved rail, alongside a retained Browser launcher when links have been opened.
`nativeReadingAuxiliaryLauncherPosition` supplies its actual workspace seat to
the fold, including Browser splits and narrow-window stacking.

The host scopes `threadRelatedExecution` to Report's referenced execution reader.
Running, waiting and completed references keep the exact execution title
(instruction, then timestamp fallback) and the Harness's thread emoji. The
heading waits for the selected row rather than borrowing the latest catalog
title while loading; ordinary Agent execution Sidecards keep their heading policy.
In the current document, the mounted turn determines when its live work ends.
While the turn loads, activity comes from its exact manifest row and catalog
execution. Running references show live work automatically. Waiting references
in the full reader can offer the work control. Completed references keep the
final reply, footer and ordinary non-work facts. After an accepted send from a
Super Thread, its active referenced execution shows the submitted text and a random emoji.
The Report visit retains that emoji by exact Thread/execution identity, including
same-execution steering, folding and catalog refresh. Later accepted sends to the
same execution replace only the text. Whitespace is collapsed for the heading;
blank text uses the exact execution's ordinary title/instruction/timestamp fallback.
The shared heading truncates long text to two lines and exposes its full text on
hover. Only the still-current composer/selection visit may install this title;
other active readers keep their existing heading policy. The submitted heading
stays in place through completion until naming supplies a title for that exact
execution. The reader then displays the title and Thread emoji together. A
missing name keeps the visit-local heading, and leaving the Report retires it.
See the [Report admission contract](../../../../../design/reading.md)
for lifecycle details.

The outer reading stack can accept a `panelFrontIdentity` for a route-retaining
Host container. Its default remains the document identity. Report continuation
uses a stable native slide container inside that single outer stack; the Host
still keys each production document by route. Retiring a Report therefore cannot
tear down or replace the new route's outer motion/Close owner. See the
[continuation slide notes](../../../../../design/reading.md).

Report Close supplies `NativeReportPanelReturn` during parent preparation and
return only. `NativeReportSidecardPresentation.updateLayout` cancels pending
admission while retaining active selection for this phase; readiness loss or
suppression cannot widen the main reader. Completed route unmount calls `cancel`;
explicitly cancelling return restores normal readiness/admission. Covering and
execution continuation do not opt into this retention policy.
`nativeReportMainReturn(size:)` retains the real reader in a native carrier and
calls the same `NativeReadingPanelReturn` as Agent. The carrier travels with a
rounded aperture; its reader scales uniformly and fades over the first 80%.
Travel ends at 86%, followed by the shared shell handoff through the final 14%.
Return preparation freezes WebKit at the displayed column size.
Each Report Sidecard retains its displayed seat and rounded mask, and fades
its current opacity in place through the same return.
Both carriers use the stack's monotonic start time, duration and Agent return
curve `(0.3, 0, 0.2, 1)`. Native completion remains generation-fenced. Cancelling return restores the
untransformed reader and lets the partially revealed Overview backdrop fade
back out. Opening the same Report again during that reversal preserves its original
completion time. Its native host stays drawable until the reversal finishes. A new
transition supersedes the pending freeze. The [Overview filters](../../Host/Overview/README.md#tags-and-filter-transitions)
share this return and reversal clock. Route unmount retires the hosting content. There is one live reader per surface, without a bitmap copy.
The [Overview return replay](../../../../../demos/moku-panel-transition/README.md#overview-filters-on-report-close)
exercises the Report Close control and reopening during the return. It measures
the two filters and checks input ownership. The [Report Close contract](../../../../../design/reading.md)
describes the reader carriers and their ownership.

`NativeRelatedExecutionEntrance` owns Report referenced-reader admission. It
reuses `NativeReadingContentPreparation` to wait for real row content and native
Markdown parsing, then fades one retained native host over 200ms. Only opacity
animates; reader geometry, resource leases and navigation remain with their
existing owners. Its preparation indicator stays visible until admission and
hidden readers are excluded from pointer, keyboard and accessibility interaction.
Streaming, refresh,
and read-error recovery do not repeat it; selection identity owns a fresh visit.

`NativeReportExecutionScroll` wraps the related-execution capability with that
admission gate. Manual reference selection retains the fade. A trackpad edge
selection turns to the admitted page above or below, following related list order.
A finished or historical
send gives the submitted page one scroll seat. Its heading and inline
connection label can enter from below immediately while the outgoing viewport
moves up. Both viewports retain their layout size. The received execution
prepares behind its connection state in that same seat. Landing and real
content readiness jointly admit its reader. Stale callbacks are scoped to the
visit. The Report's Back button lives outside this carrier.
`NativeReportSidecardPresentation` owns the selection and execution visit alongside
Browser/list admission; accepted continuations are visit-local and independent of
the authored reference list. The window supplies one presentation per route.

`NativeSettingsChoiceButton` presents role modes with a full capsule hit shape, selected
checkmark, native button keyboard behavior and accessibility selection. The
Settings panel's opaque background is independent of these small glass controls. Harness advanced options retain their native disclosure and expand the label’s
hit shape over trailing row space with a 32-point minimum height. Expansion stays
local to the editor and never changes retained field values or saves by itself.

## Numbered navigation

[NativeVimNavigation](Conversation/NativeVimNavigation.swift) scopes the command hold and reading commands to the key workspace window. [NativeVimTargets](Conversation/NativeVimTargets.swift) registers window-coordinate regions and their existing open actions. A number temporarily occupies the card or source emoji seat. Editors, marked text, sheets and embedded web inputs retain their native input handling. The opt-in composer maps Command–Return to its enabled Send action. Ordinary Return inserts a line break.
