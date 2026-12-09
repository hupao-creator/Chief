# Overview layout and Super Thread presentation

The [Overview guide](../app/macos/Sources/Host/Overview/README.md) owns membership,
filtering, camera and layout. [Report](../internal/plugins/applications/report/README.md)
owns documents, exact execution references, binding and cover admission.

## Layout and camera

The logical 1×1 grid cell is 320×196pt with 16pt gaps; 1×2 is 320×408pt and
2×1 is 656pt wide. All window sizes share these metrics at the default 1× camera.
In a 1512×900pt client area with filters and the idle Moku Dock, the framing
region is 1384×840pt. Twelve 1×1 cards occupy four columns and three rows
(1328×620pt). Card text keeps its declared point sizes.

At the default 1× camera, the card origins in this layout are x = 92, 428,
764, 1100 and y = 140, 352, 564. The grid is centered on the logical window.
The top directory bar, left filter column and Chief Bar float
above the canvas. Card framing and collection budgeting use the full window.
The filter controls stay in place when the cards scroll.

The pure solver returns placements and bounds from one input.
Cards from lower rows can fill continuous interior gaps across packing bands.
For example, a 2×1 card can sit beneath another wide card between two tall
cards while a single card stays in the row below. The four-card
mix of a wide card, a tall card and two single cells fills a 3×2 or 2×3
rectangle according to the usable viewport and available rows. Fitting layouts
remain centered with zero scroll range when their projected width leaves at least
16pt on each side. The preferred packing margins do not create travel.
Overflow uses additional columns to the right with bounded
horizontal scrolling. Only a tallest card that exceeds the available height
requires uniform scaling. Readers, Settings and content updates retain the scroll
position, clamped when the legal range shrinks. Layout and card motion use the
latest structural revision and sample interrupted poses.

Agent card titles reserve one line and truncate at the tail so title swaps do
not shift model, time or body content. Empty, missing and error facts keep their own
presentation; zero Git line totals omit the extension, while unavailable totals
do not become zero. Read-only ink does not inherit disabled-control dimming from
Moku's input overlay. Canvas/card accessibility groups precede gesture/action
attachment so repeated descendants do not each create an open action.

Source: [layout](../app/macos/Sources/Host/Overview/NativeOverviewLayout.swift),
[camera](../app/macos/Sources/Host/Overview/NativeOverviewCamera.swift),
[card text](../app/macos/Sources/Shared/PluginUI/Cards/ThreadCardText.swift).

## Cover dimensions and ownership

The passive cover's logical viewport is 360×322 CSS pixels. Its artwork sits
6pt inside the top and sides of the card's single glass surface. A 320×408pt
card shows the cover at 308×275.5pt with four continuous 16pt corners.
The metadata starts 4pt below the 308:360 layout slot and retains
its 134.5pt height. The artwork extends 12pt into the space above the title,
so the title and badge keep their positions. In Light appearance the title uses
the Agent card's raster-scaled 15pt Inter at weight 620, the 11pt update time
uses opaque secondary ink (#42464B), and the introduction uses opaque body ink
(#33312F). Dark appearance uses 15pt Inter at weight 620, a white title
(#FFFFFF), near-white update time (#EEE8ED) and near-white introduction
(#FAF6F8). One outer 1×2 card owns open/archive actions. Individual cards, carousel
pages and member grid cards show up to three lines of the authored introduction.
The metadata keeps 18pt top and side insets and gives the remaining height to
the excerpt. Longer introductions truncate at the end of the third line.

`coverHTML` persists separately from report HTML and has its own revision. Catalog
carries only that revision; mounted covers query the matching source. A bounded
16-entry source/revision/appearance cache holds markup and a final-frame poster,
not live browsers. Nonpersistent WebKit disables author scripts, navigation,
external resources and input. Invalid/missing cover content leaves native actions
usable. Authored internal whitespace is content, not an inferred crop or padding
error; the host scales the full logical canvas uniformly.

Source: [cover](../app/macos/Sources/Plugins/Applications/Report/NativeReportCover.swift),
[card](../app/macos/Sources/Plugins/Applications/Report/NativeReportCard.swift),
[Report model](../internal/plugins/applications/report/model.go).

## Playback and collections

Finite CSS timelines finish within six seconds. A recognizable title/key visual
is present at time zero and the final composition communicates the result.
Standalone cards hold the last frame five seconds and replay. Collection covers
play once per selection and hold until selection changes; reselecting gives a
new run. The 11s carousel dwell begins only after entrance and actual WebKit
playback acknowledgement. Inactivity, hidden viewports and cover gestures pause
motion. Neighbor preloads stay at the beginning. Theme is source-keyed and live.

Core Animation moves both retained cover views and reveals their metadata on
one 460ms clock. Backward motion mirrors the shared ink mask.
Open/archive recheck the actual selection and motion owner,
including actions from an already-open native menu. Hover mounts the bottom
capsule over the fixed cover viewport without shifting the cover, metadata or
upper-right count. Both capsules use Liquid Glass. The cover, spacing and
metadata sit over one stationary, untinted Regular glass backdrop shared in style with
standalone cards and members in the collection panel. Carousel metadata uses the shared Report layout and emoji-tinted Clear glass badge.
Retained focus and menu tracking do not extend hover
visibility. The hovered controls retain native keyboard/accessibility operation; on exit
the entire bottom control surface unmounts, including hit/AX children. Menu
tracking pauses automatic paging. Stale removed-member actions are rejected.

The collection is a native presentation of real Report identities. Returning
to a collected report holds its cover for direct reopening. Archive operates on
the real member. The current space determines its remaining membership. The
Unread preset presents each eligible Super Thread as an individual card.
[Collection budget and reading ownership](research/collection-space-budget.md)

Source: [collection](../app/macos/Sources/Plugins/Applications/Report/NativeReportCollection.swift),
[members](../app/macos/Sources/Plugins/Applications/Report/NativeReportCollectionMembers.swift),
[playback](../app/macos/Sources/Plugins/Applications/Report/NativeReportCoverPlayback.swift).

[Geometry and mounted-state properties](../app/macos/Sources/Host/Overview/README.md#property-boundaries)
cover bounded generated layouts and latest-state convergence. They do not cover
Report content, physical gestures or appearance. Current [external benchmarks](../tools/benchmarks/README.md) measure
fixed-count app workloads; internal CPU probes do not establish visible frame
pacing, GPU attribution or complete interaction coverage.
