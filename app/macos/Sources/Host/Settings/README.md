# Native settings

Ordinary Agent settings attach to the workspace's [published provider configuration](../../../../../internal/services/dispatchconfig/README.md).
Onboarding and workspace prefetch request discovery. An open ordinary editor
reads the stored presentation on reconnect before native discovery, and consumes new presentations when the runtime publishes a changed version. A failed
refresh retains the provider's previous choices across restarts. Thread and
execution-profile editors use their own settings scopes.


The form below the map edits the selected coordinator. Antigravity uses the account configured in its CLI. The upper row uses the coordinating capability from the plugin descriptor.

Settings form controls use system SwiftUI/AppKit controls on the existing macOS
26 minimum. The page's `nativeSettingsFormPage` environment selects system
popups, rounded text/secure fields, switches, bordered action buttons and AppKit
plain text editors; embedded Thread editors retain their existing presentation.
Rows still own labels, descriptions and announced validation errors. Help buttons
open native popovers, and text editor height is adjusted with a keyboard-accessible
Stepper instead of a custom drag grip. Native text editing retains composition,
selection, Undo, label activation and the draft close/save gate.

| Settings surface | Native interactions |
| --- | --- |
| General | Interface theme popup, Vim navigation switch and full-screen wallpaper switch |
| Chief | Transparent coordinating Agent and dispatch-target icon buttons, execution fields, routing preset capsules and custom text editor |
| Task Orchestration | Role gallery, staged agent/model/scenario editor and identity generation |
| Tag and Super Thread | Inherited and independent choices, Super Thread pause, Harness seats, native execution fields and live capability animations |

Tag and Super Thread offer Use Chief and Configure separately in Settings and
onboarding. Super Thread also offers Agent off. Settings exposes explanations
through native tooltips and accessibility hints, and onboarding shows the
selected explanation below the choices. An independent choice starts from the
current Chief configuration when the role has no retained independent profile.
Settings stages edits until panel close. Onboarding saves at its step boundary.
A paused Super Thread retains its settings, reports and pending work, and can
continue through onboarding without an available execution profile.

Both role editors omit permission choices. The
[Runtime permission policy](../../../../../internal/core/runtime/README.md#background-execution-permissions)
applies to inherited and independent work.

Report and Tag show the current Moku draft beside the inherited Agent in Settings,
and the saved profile in onboarding. The Agent icon/title is centered in the same
32-point first-row content area as the model label/control, using the form's
vertical padding. The read-only details reuse the Harness's native
fields and catalog statuses, including model, reasoning and other execution
parameters. Advanced options remain expandable where the inherited role has advanced fields;
opening them does not edit or save the configuration. All exposed value controls
remain disabled. They join Moku's saved resource even while a role-mode save is pending,
so a retained independent profile cannot supply the inherited details or catalog.
Resource loading, errors and retry remain visible; retry stays enabled while
configuration fields are read-only. Missing/unavailable Agents and unready
resources prevent onboarding from advancing. Returning to independent mode keeps
its retained choices.

Each Settings opening gives Tag and Super Thread independent animation visits. Once
playback starts, switching tabs and returning shows the completed composition;
closing and reopening Settings permits both animations to play again. An
interrupted playback settles to its final frame. Onboarding retains its own step lifetime.
The Chief map and both capability animations share a centered illustration panel
up to 640 points wide, extending up to 40 points beyond each side of the
560-point form. The Settings scroll document reserves at least 30 points on
each side of the panel. The illustrations have 16-point horizontal and 14-point
vertical padding over a noninteractive regular Liquid Glass backdrop with a
29-point corner radius. The backdrop uses the panel’s appearance, with an
opaque settings color and a fine outline under Reduce Transparency. At narrow
widths, the panel fits the viewport and the illustration canvas scales
proportionally below 500 points of inner width so the composition and its hit
regions stay inside the panel. Below 320 points of panel width, the padding and
corner radius also scale proportionally. Onboarding presents the animations inline.

All controls keep their existing bindings, availability and pending/save/error
gates. System menu items carry option indexes separately from titles, preserving
duplicate display names and opaque UTF-16 option IDs. The interaction registry
preserves discrete-change semantics. Agent mode choices register as selected
actions (`off`, `inherit`, `independent`) rather than a separate enabled switch.

The shared role editor's inheritance and Harness choices define a capsule hit
shape inside each plain button label, after its full-width frame and surface.
The entire visible capsule, including the space beside its text, selects the
choice in both Settings and onboarding.
The shared choices retain their interactive capsule glass in Settings and
onboarding; selection, save gates and capability checks are unchanged.

The coordination and dispatch map uses transparent 48-point seats, hover surfaces
and keyboard focus rings. Targets use icons, selection underlines and dashed
paths rather than checkboxes. The last selected target remains fully opaque
while removal is disabled.

In Settings the two rows, character and paths use the shared illustration panel.
Core Animation owns the host handoff, engine exchange, target feedback, scripted gaze, idle poses and dashed connections. Changing hosts retargets each curve from its current source position. Window visibility controls the recurring dash and idle tracks. Natural eye blinks and small random glances keep their independent one-shot clock.
Each animated dashed path takes the adaptive accent of its current target
Harness. A Harness without a theme color uses the Settings accent.
The coordination and dispatch accessibility group contains the individual
buttons. Onboarding uses the inline compact map and the Settings accent for its paths.

Settings and onboarding use the animated eye character for every
coordinating Harness. Its vector body, idle motion, handoff and target-gaze
feedback use the native renderer; no sphere artwork or fallback sphere gradient remains.

Model, thinking/effort and variant choices use the same AppKit `NSPopUpButton`
as other selects in Settings and onboarding, including compact role panels.
`NativeModelSelector` delegates to the system select in these environments;
Harness catalog, default and dependent-choice mapping remain at their callers.
Embedded Thread editors retain their capsule/popover presentation.

Mounted semantic controls invoke production callbacks. The [Settings e2e
contract](#e2e-contract) covers its selected preset/save/reopen journey.

[NativeSettingsNavigation](NativeSettingsNavigation.swift) shares section selection
and the close gate between page controls and [semantic workspace actions](../Interaction/README.md).
Programmatic close and the global Overview command preserve IME protection,
invalid-field focus and save flushing. Quit waits for the pending valid save
before Runtime teardown; invalid or failed saves offer Keep Editing and Quit
Without Saving. The existing bounded cleanup deadline and repeated Quit remain
available.
The Runtime publishes each Harness’s eligible roles in the plugin catalog. The coordination map lays out the Chief Host row and the Agent Thread dispatch row independently. Keyboard travel, character handoff and the start of each connection use the host row. Connection endpoints and selection feedback use the dispatch row. Tag and Super Thread use their own role rosters for both the illustration and the independent picker. Onboarding shares these controls. [Harness role declarations](../../../../../internal/plugins/harness/README.md#3-声明可用角色和能力)

The horizontal header starts with Chief Agent, followed by Task Orchestration, Auto-Categorization, Super Thread, any
other enabled application sections and General. Each opening selects Chief Agent, including after
disconnection. The coordinating Harness form labels its model selector Chief Model.
Native tab semantics, a selected underline and roving keyboard
focus are shared at every width. The header scrolls when its tabs no longer fit.
The 18 × 2 point underline uses the measured center of the selected button. Core Animation
moves its layer with a 220 ms perceptual spring and redirects an interrupted move from its
visible position. Reduce Motion places it directly under the selection.
Switching sections scrolls the whole padded form to its top, retaining the same
18-point content inset whether the selected form fits or overflows. In short viewports the outer shell scrolls back to its top as well. Form width follows the
panel rather than SwiftUI's overflow-dependent scroller proposal, keeping its
form and illustration columns centered on the same axis with or without overflow.
Horizontal padding keeps controls clear of the native gutter. Chief starts with
the coordination map. Tag and Super Thread start with their capability
illustrations. Each form follows its illustration, with inline Harness fields
and advanced options.
Unavailable selections fall back to Chief and normalize when the available sections change or the page mounts. When disconnected, the selected tab stays in place and Agent forms show a connection notice until the Runtime is available. General stays editable offline.
Thread archive data and commands remain independent of Settings.

The Settings page and its header eyes share the Dock’s local dark appearance.
The page’s AppKit host uses Dark Aqua for its background, native controls and
attached menus. Help popovers use the page’s color scheme. Onboarding shares the form
components and supplies its own local dark appearance. The selected Harness
mark on the black Chief character uses its dark-surface colors throughout a host switch.

Settings is an Overview-only modal expansion of the resident Moku Dock. The
same capsule grows toward a centered 780-point-wide surface, starting at a
900-point preferred height and growing with the active form, bounded by 24-point
viewport margins. Its expanded surface uses the opaque native
`NSColor.windowBackgroundColor` without a tint or Liquid Glass, including with
Reduce Transparency. The resident eyes keep their white ink as they
travel into the reserved leading 30-point header column, and return to the
composer with the shell. A single
Close button replaces the full-page traffic-light/back capsule and its 74-point
safe area; the main window retains its own native controls. When the page has less than 220 logical points of page height, the entire settings shell
also scrolls so its chrome cannot make form controls unreachable. The resident
eyes scroll with the header so they stay with their seat above the form.

The header face slot owns a three-second primary-button hold. Reaching the
threshold presents one native confirmation sheet. Early release, drag outside,
window resignation, cancellation or unmount retires the hold. Cancel keeps the
Settings visit. Erase and Restart requires a connected Runtime and reserves the
native client lease before stopping work. The [profile maintenance
contract](../../../../../internal/platform/profile/README.md#factory-reset)
defines the erase scope and recovery. [The mounted reset replay](../../../../../tools/e2e/README.md#settings-factory-reset)
drives the header and both sheet buttons.

The scene blurs Overview and blocks pointer, keyboard and accessibility access
to the canvas until the capsule finishes returning. While Settings is open,
the native Dock exposes the mounted form's own accessibility controls.
Super Thread covers and card text keep
their normal contrast beneath the animated workspace blur and shade, including
the clear frames before expansion and at the end of the return.
The [populated Overview replay](../../../../../tools/e2e/README.md#settings-over-a-populated-overview)
checks these frames in both directions. Close, Escape and backdrop click share
`NativeSettingsNavigation`'s draft gate; backdrop clicks never reach Overview.
Native menus and IME retain their Escape priority. The composer retains its draft beneath Settings.
Incoming messages and interventions cannot replace Settings. On release, a
pending intervention takes its ordinary priority over the retained composer.

[NativeSettingsTransition](NativeSettingsTransition.swift) admits and retires
the modal visit. The resident Dock fits the underlying Bar to the current viewport
while the live page keeps its expanded layout. [NativeSettingsReveal](NativeSettingsReveal.swift)
moves the resident material, page aperture and unscaled face on one spring.
When a notice is on screen, the Bar keeps its layout while the form mounts.
If the notice is already folding, Settings takes over at the displayed shell
and eye positions when the form is fitted.
The eye seat converts the host's motion to its own layer coordinates. The
charcoal fill, rim and shadow stay on the Bar through the frame that retires the page.
The 420 ms smooth spring drives the shell while the live form fades in over
220 ms or out over 120 ms. Redirecting an open or return uses the currently
displayed bounds and keeps the same form, scroll position and editor. Viewport
resize, inactivity and Reduce Motion settle the requested endpoint. Overview
keeps its native hosting view through the visit. Core Animation moves its blur
to 12 points and its black overlay to 8% opacity. An interrupted open or close
resumes from the displayed values. The [mounted window replay](../../../../../demos/moku-panel-transition/remaining/README.md)
samples the advancing shell during a real main-thread hold. Its return recordings
check the shell, both eyes and the modal handoff against the Bar before opening.

The application menu and Cmd+, are enabled only for a loaded Overview. Direct
presentation and semantic requests enforce the same boundary; reading and initial connection/recovery pages cannot open Settings or implicitly
navigate to Overview. A previously loaded Overview can open Settings while
disconnected.

[NativeSettingsModel](NativeSettingsModel.swift) loads public settings and Harness presentation. [NativeSettingsDraft](NativeSettingsDraft.swift) keeps editable, ready and committed state separately. Page, control and native text-editor adapters present that state; the [Runtime](../../../../../internal/core/runtime/README.md#settings) remains persistence and validation authority.

Opening Settings starts a page-owned commit boundary for the entire `moku`
configuration and the `tag.settings`/`report.settings` records. Every choice,
switch and text field edits the retained draft. Debounce, blur, composition
completion, reconnect, explicit retry and saves from other sections exclude these
unaccepted role edits. Other application settings and onboarding retain their
existing persistence behavior.

Close, Escape, backdrop and semantic navigation accept the three roles in one
settings snapshot. Quit also accepts and awaits that snapshot before teardown.
Invalid guidance, active IME composition or incomplete active model choices block
closing and keep the editor available. Plugin-local incomplete profiles and Claude
custom text live in a visit-owned, scope-keyed editor draft across tab, Harness and
mode changes; inactive/off configurations do not block closing. Complete dependent
model/provider choices still emit one typed group through the advertised schema.
Opening initialized settings reuses saved execution profiles; explicit refresh
reloads native catalog facts without writing the draft.

The accepted write outlives the page animation. Reopening while it is in flight
starts a new boundary, so later edits cannot drain into the earlier close's write.
Offline close retains an accepted pending snapshot for reconnect. Failures retain
the exact draft, expose the existing global error/reopen path and keep retry and
revision-conflict reconciliation available. A rejected quit restores the open
page's boundary. Successful normalized responses rebase later edits without
overwriting them; inherited Tag/Report previews follow the Moku draft while their
catalog reads continue to use saved resource identities.

Returning a local draft to its saved value adopts any newer streamed settings
without issuing a redundant write. Persisted routing guidance is normalized,
while the nonempty editor retains its exact text and native Undo ranges after
save. Equivalent saved text still adopts unrelated streamed settings without
an unnecessary write. Later typing and an enabled empty routing editor remain
intact when unrelated fields save. Saving a change from nonempty guidance to
empty text still stores null and closes the editor.

Claude uses the shared Settings group, defaults toggle, model/effort/permission
selects and CLI status. Its model menu retains a custom-identifier choice for
native aliases and models outside the advertised catalog; selecting a catalog
model still updates dependent effort choices as one draft group. An uninitialized
execution profile displays loading status until native discovery returns.
Unknown thinking capabilities show a warning and defer execution-profile effort
confirmation to native `get_settings` during save. Only advertised effort-based
models require an effort choice before submitting the draft. Known unsupported
choices, disabled models and native applied-value mismatches still reject saves.

The connected workspace starts installation discovery and prefetches the real
typed settings resources before Settings opens. Each Harness starts configuration
acquisition after its independent installation reply confirms it is installed;
missing or failed installations do not enqueue speculative CLI/catalog reads.
Enabled Harness defaults, Moku execution profiles and enabled independent
background-configuration application scopes load through the Core client's bounded discovery admission (four active reads,
one per Harness). Inherited roles use Moku's exact saved resource, including
while an independent-mode draft is waiting to save its source change. They do
not introduce separate application presentation reads or retry loops. Independent
roles own distinct resources/workspaces. Settings and onboarding can render the current role draft using the latest usable role catalog or the same Harness’s Chief catalog while the independent read runs. A failed update preserves the fields and offers retry. Each Harness queues execution resources before ordinary Thread defaults
in the same bounded batch. Defaults do not wait for every execution scope to
finish its retries; each scope keeps its own bounded retry lifetime. Onboarding
joins only the execution resources it actually mounts (or the ordinary resource for a
Harness without execution-host capability). Defaults remain prefetched for Settings
and explicitly opened editors can still demand their resources immediately.
Slow native discovery does not occupy every Runtime command
slot or prevent unrelated Harnesses from loading. Page/Harness selection shares
an in-flight read and reuses successful resources across mounts; thread editors retain their own lifetime.
The draft publishes an adopted saved revision directly to prefetch. When a
local Chief/Codex save returns the submitted profile, its fresh catalog serves
the new binding. Other saved source changes reload the affected resource.
Removed scopes/cwds,
installation changes, disconnect, authority replacement and full reload retire
the corresponding cache. Draft edits and unrelated streamed revisions do not.
Background failures, including plugin-reported presentation failures, retry after
1 and 3 seconds, then retain the error for the
editor's retry/refresh. Execution-snapshot errors also remain retryable even
when the native presentation itself loaded. No background retry loop runs
indefinitely. Closing Settings leaves workspace acquisition running.

Onboarding joins the retained execution surfaces its next pages consume before
admitting a Harness. Its
ready roster constrains Moku and background-role choices for that discovery visit;
resource errors remain per Harness, and successful resources mount immediately.
Installation retries join only that Harness's read, independently of an unfinished
roster scan; periodic replies retain successful resources when facts are unchanged.
A successful response with an embedded CLI/catalog error or missing saved execution
snapshot cannot certify configuration readiness. See the
[onboarding contract](../Onboarding/README.md).

Installation discovery distinguishes not-yet-loaded, initial loading, successful
(including empty) and failed reads. Moku shows a compact native progress notice
until the roster is known, rather than an empty dispatch diagram or premature
provider validation. Empty rosters prompt users to install a supported Agent on
their Mac and retry. Failed or
partially failed detection exposes a retry action and the detection error. Only
a successful roster can establish that a saved provider is unavailable. Periodic
refreshes keep a successful roster visible. Stopping discovery cancels its probe
and fences late completions so reconnect/reload can start a fresh read.

Plugin descriptions use value equality, so unrelated catalog transactions do not
invalidate Settings readers when enablement and availability are unchanged.
Independent installation replies publish a dictionary entry only when its value
changes, and successful replies remove an error only when one exists. Real path,
status, message and plugin changes still propagate; discovery readiness, retries,
detail refresh sequences and cancellation retain their existing lifecycle.

The shared Harness editor also shows native progress during initial acquisition. Read failures take precedence over an allocated surface and expose retry;
execution-snapshot failures do not also claim that the profile is merely unpinned. Harness-owned refresh/status controls remain responsible for their catalog states.

The page's shared text-editing scope aggregates composition by editor owner.
Both Moku and contributed application textareas report native marked-text
lifecycle directly, including when their window is not the key window. Ending
or unmounting one editor releases only that editor's composition; unrelated
text-field notifications cannot clear another editor's close/save gate.

Saves carry expected settings revision. Success adopts the normalized response as the new base while retaining later local edits. Conflicts reconcile against the returned latest state; an obsolete failed save does not discard or block a newer ready draft. Current failures remain visible.
While editing, a publication that only fills missing Chief execution profiles can
join the open draft, including the initial resolution of an automatic host.
Settings also checks for this change on a stale save receipt. Independent choices
survive and remain staged until close. A competing change to the same profile
keeps the conflict and retry controls.

During [first-run setup](../Onboarding/README.md), a stale draft can reconcile
automatically when applying the local and remote changes in either order gives
the same settings. Overlapping edits use the ordinary conflict controls.

Moku displays its concrete saved execution profile. Background editors select inherited Moku configuration or an independent snapshot; switching back to inheritance retains the independent choice for later reuse. Moku, Super Thread Agent and Tag Agent use their built-in system instructions; settings do not expose full system-prompt replacement. Chief's “Task Orchestration Preferences” (任务编排偏好) offers Economy, Balanced,
Performance and Custom separate capsule buttons after its basic execution fields
and before Advanced options, including the complete Custom guidance editor.
The production Settings entry uses `.compact, showsRoutingGuidance: true` for
its map. Routing insertion and the compact row rhythm follow that explicit
routing opt-in as well as the full Settings presentation. The visible execution
field order is model, reasoning effort, Task Orchestration Preferences, then Advanced
options. The compact onboarding map leaves routing guidance disabled.
Moku rows use 12pt vertical padding instead of the default 15pt; label hierarchy,
advanced disclosure padding and description spacing retain their existing metrics.
The Custom editor places a transparent multiline AppKit viewport over a
16-point rounded Regular Liquid Glass backdrop. The backdrop uses the panel’s
appearance and uses an opaque, outlined background with Reduce Transparency. The
editor shares [Chief's animated insertion point](../../Shared/PluginUI/README.md#cards-composer-and-forms),
using the adaptive label color for its core. The text viewport uses symmetric
16-point horizontal and 12-point vertical text insets. The empty editor's hint
uses the same text origin, paragraph metrics and wrapping as typed text,
aligning with the first insertion position. The hint stays outside the editable
value. The insertion point indicates focus without an accent outline. Validation
uses a danger outline. AppKit owns selection, Undo, IME and accessibility. See the
[native editor replay](../../../../../tools/e2e/README.md#custom-task-orchestration-editor).
The preset buttons reuse the role-mode choice style, show a checkmark on the selected item and
wrap into fewer columns as the window narrows. Each capsule includes an info
icon and exposes its own localized explanation as a native tooltip and
accessibility hint. The whole capsule, including the icon, selects the preset.
The preset explanations use cost-effective and frontier model categories. Runtime
owns concrete model names and routing guidance. The saved
`moku.routingPreset` activates general routing guidance on the next Moku
execution. Custom restores the separately retained `moku.routingGuidance`
text editor and is saved explicitly, including when empty. With no saved preset,
nonblank manual guidance opens as Custom; otherwise Balanced is selected.
Opening Settings does not write or replace an existing preference. Selecting a preset and
switching interface language never replaces that text. Tabs use discrete
draft semantics, retain keyboard/accessibility selection, and localize through
`DesktopLocale` in Chinese and English. Custom text keeps its existing validation,
composition and close-flush behavior. Runtime injects routing priorities without fixed model mappings or candidate
groups; native creation admission still owns availability. See
[model routing policy](../../../../../internal/services/moku/README.md#model-routing-preferences).
A running execution/batch retains its admitted profile. Plugin availability still limits application sections and the Moku Harness roster;
Settings does not expose plugin enablement or service-restart instructions.

The [landing setup demo](../../../../../demos/landing-setup/README.md) mounts the
same Moku coordination map with an in-memory settings model. Its `.compact`
presentation omits map labels and Task Orchestration Preferences. Settings also uses this map presentation and shows the four preference choices directly. Both presentations
use the circular vector avatar with the same selection, handoff
and target feedback; the Settings page retains its native execution editors and saved values.

Changing the coordinating Harness is rejected through the existing save-error
path while Moku or any ordinary Agent Thread is busy, including pending input
and waiting interactions. Other settings remain editable. Switching saves the previous conversation as read-only history.

The [Settings e2e contract](#e2e-contract) exercises a mounted preset save,
close and reopen against the real Runtime. It does not certify four-Harness cold
capacity, arbitrary resource discovery or every Settings/IME combination. The
[Settings demo](../../../../../demos/settings-navigation/README.md) uses fixtures
and cannot establish Runtime persistence.

Automatic installation checks request each Harness independently. A completed
row becomes usable while slower rows remain checking; an available Moku host's
editor is not blocked by unrelated installation discovery. Periodic/activation
checks do not force environment invalidation. Explicit recovery and installation
still refresh the environment. Generation checks fence late replies after reload
or disconnect. These reads never change the settings draft.

Each prefetched source has its own five-minute revalidation schedule and retry
budget. Adding a Harness or saving another role leaves its pending read, retry
delay and readiness intact. Mounting or activating a global editor reuses a
successful matching presentation for five minutes after the read. An expired
on-demand preview revalidates on entry or activation. Explicit retry can refresh
immediately. A mounted global editor keeps a settled failure available for
retry across visits. Thread editors retain their activation refresh. OpenCode execution editors await model availability filtering on the original read or an explicit retry. Ordinary Thread settings can present the early native list and reread while filtering finishes. The shared Agent configuration loading notice uses the compact skillet beside its localized text for every Harness and the Chief roster.

AppKit owns the system select's menu tracking, keyboard navigation and cancellation.
Settings keeps its existing page Escape handler; embedded model popovers retain
`NativeSettingsEscapeCancelling` for document-level navigation.

The production [onboarding panel](../Onboarding/README.md) and Settings mount
the same `NativeRoleConfigurationPanel`, map, Harness fields and typed application
background editor. `nativeSettingsCompactPresentation` suppresses group explanations
while the background editor keeps its three mode choices and their explanations.
Tag and Super Thread keep their production animations while configuration stays immediately available. Each tab
visit plays once and retains its completed composition. Leaving the tab unmounts
and cancels its animation; inactive/hidden windows settle an interrupted playback
to the final frame without replaying on activation. Tag pauses SpriteKit after
rendering its final frame. Settings has no onboarding progress
or admission steps. Onboarding alone omits Task Orchestration Preferences. `draft.flush()`
awaits accepted writes and rejects incomplete/composing/failed edits before a
step can finish. `flushForQuit()` retains its retired-draft semantics.
Harness editors report acquisition and incomplete local model choices through
`NativeSettingsReadiness`; the Host does not inspect provider fields.

Settings starts with a 900-point preferred height and grows to the active tab's
natural document height (including header and form insets). The shared Dock shell
keeps its 780-point preferred width and caps both dimensions to the workspace
viewport with 24-point margins. Chief Agent, Auto-Categorization and Super Thread use this same sizing,
including inherited and independent Harness forms. Smaller windows,
expanded editors and notices retain native scrolling; short viewports also scroll
the whole shell so navigation remains accessible. No scrollbar is hidden to fit
content.

The **Super Thread** tab configures Super Thread Agent through the
`report.settings` identity. Its mode choices are Agent off, Use Chief and
Configure separately.

An independent editor opens its selected Harness in the role's own workspace,
including before its mode is saved. The settings admission gate checks local
draft readiness. The Runtime save checks shape and revision and commits the
profiles together. Native catalog acquisition belongs to the editor resource.

All Harness advanced-options headers retain the native disclosure, with a
full-width label and 32-point minimum hit height. Title, chevron and trailing space toggle the same
disclosure; native keyboard activation, localized expanded state, disabled gates
and the semantic interaction binding remain available. Collapsing retains values.

DesktopPreferences stores report close times, the latest foreground close,
qualified visit and default collection preference in the local profile. Selection
and onboarding writes preserve these records. Current space membership
and carousel selection are session presentation state. See the
[reading contract](../Overview/README.md#viewed-application-collections).

## Mounted Harness settings property

A generated failed refresh retains the typed publication while the acquiring session reports the failure. [PBT-HARNESS-SETTINGS](../../../../../tools/verification/pbt/README.md) mounts
the Chief Agent page and its four plugin editors. Generated visits select hosts,
models and reasoning efforts or variants through the mounted control registry.
They open fresh profiles, saved profiles and an isolated
[Alpha settings record](../../../../../tools/verification/pbt/settingspeer/alpha-settings.json)
with a Codex thinking choice. The oracle checks the displayed selection, notices,
close gate, closed-page errors, full settings and revision after a cold read.
A delayed initial profile can arrive on the settings stream or first appear on
the save receipt. An overlapping external edit requires explicit retry.
Installation and catalog failures have visible feedback that clears on recovery.

The [command peer](../../../../../tools/verification/pbt/settingspeer/main.go)
reopens SQLite and calls the real Runtime and four Harness normalizers. It
supplies deterministic installation, catalog and import replies. The test controls
delivery to the native settings model and typed sessions. Workspace transport,
automatic prefetch timing, native CLI authentication and physical input have
separate verification boundaries.

## E2E contract

[`E2E-SETTINGS-001`](../../../../../tools/e2e/README.md) operates the actual
`moku.routingPreset.economy|balanced|performance|custom` mounted action controls.
The fresh connected profile uses real Runtime and Codex discovery. From Overview,
the runner opens Settings, verifies that Chief Agent is selected, opens General after the two role tabs,
checks the three defaults and the effective AppKit appearance after selecting Dark, Light and Follow System,
then returns to Chief Agent and activates an unselected Economy or Performance
capsule using its observed handle, and observes its selected value after refresh.
It closes through the normal save gate, checks the exact saved preset through
public `state:load`, then reopens on Chief Agent and observes the same selection. The `settings-general.json` and
`settings-before/edited/persisted/reopened.json` artifacts and UI/API transcripts
retain the criterion inputs.

The scenario covers one preset's binding, draft, save, transport, persistence
and reopened display. It does not cover IME, custom text, shortcut/pointer input,
conflict/error recovery, other preferences or model-selection effectiveness.
Mounted-control automation invokes the production callback, not a JSON mutation.
Run receipts establish measured status; a source-level scenario definition or
successful non-GUI preparation does not establish a desktop pass.

## General preferences

General applies each edit immediately in the native workspace profile, independently of the Agent draft and Runtime connection. Follow System is the default interface theme. [Vim navigation](../Overview/README.md#vim-keyboard-navigation) and [full-screen wallpaper](../WindowNavigation/README.md#window-and-reading-navigation) default to off. A saved Vim choice is honored. Enabling wallpaper opens the current display’s picture immediately so macOS can mediate folder access. The demo holds all three preferences for its process lifetime.

## Task Orchestration

The tab reads all published ordinary-task models through `harness:dispatch-options`
on entry and when presentation versions change. Each role's model picker shows
the selected agent's published models, including native provider IDs where
offered. A saved model missing from the catalog stays visible as unavailable.

**Add Role** expands a separate glass panel below the roster. Choose a Harness,
configure its model, then describe the intended use. Selecting a model seeds
its supported options from the publication. A role can carry a Pi thinking
level, an OpenCode variant or a Codex service tier. Antigravity encodes
effort in its model ID. Changing Harness clears the model and options.

The roster draws one transparent kitchen portrait above each name. Role
generation runs in the lower panel. The Settings visit owns the request and
the editable choices across tab switches. Cancelling generation returns to
the editor. A failed request keeps its choices for retry. Closing the visit
discards an unfinished addition and fences off any late result. A successful
result appends the role to the settings draft, and the usual settings close
saves the revision. Editing a member retains its identity. A role without a
portrait uses a stable bundled kitchen character, and one without a name
displays its intended use.

Core Animation drives the panel expansion, content reveal and member arrival.
Glass backs the controls and text field. The AppKit editor draws its own text
and placeholder above the material. The animation respects Reduce Motion,
and Reduce Transparency supplies an opaque panel and field.

[Native role gallery](NativeTaskOrchestrationSettings.swift) · [Visit and generation](TaskRoleCreation.swift) · [Runtime settings and identity generation](../../../../../internal/core/runtime/README.md#task-orchestration-settings)
