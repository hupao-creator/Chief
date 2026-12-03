# Native Markdown layout

[PluginUI](../app/macos/Sources/Shared/PluginUI/README.md#reading-and-execution-disclosure)
owns the renderer. Parsing uses the pinned swift-markdown/cmark dependencies in
[Package.swift](../app/macos/Package.swift); source positions preserve raw UTF-8
identity, including normalization-distinct text, container prefixes and tables.

Bare web and email links preserve their matched destinations and surrounding
punctuation. The scanner considers each email local part from its first
eligible character. A footnote with unindented continuation lines feeds its
reduced source to the same cmark block grammar as the document. When the open
block cannot establish that the line continues the paragraph, the finalized
syntax tree determines whether it belongs to the note. A note paragraph starting
with `[` or `^` can therefore still require a full prefix parse per continuation.

## Width and native views

Native paragraph wrapping uses its proposed width without asking TextKit for a
second fitted size. Layout and placement share layout-local child measurements;
list markers, quote rules and footnote numbers have fixed leading slots. RTL
mirroring remains SwiftUI-owned. A settled reply of up to 24 top-level blocks
mounts all its top-level blocks together. Long replies in a Thread timeline, including
a Super Thread's related-execution reader, mount the first 12 blocks together.
Each remaining section estimates its height from line widths, block spacing
and nesting. It reuses the line widths on resize. Within one viewport of the
visible area, the section takes its measured height and keeps its native views
for the visit. The scroll extent can adjust on first
entry into a section or on reflow. Returning to a section preserves its layout
and block-local text selection.

Standalone documents and footnoted replies mount all top-level blocks so footnote
destinations and return anchors are available. Lists, quotes and code fences
keep their internal width and selection rules. Streaming has its own page
admission policy. Measurement and admission state belong to the current view.

In a reading timeline, tables with more than 24 rows, including the header,
mount the first 12 rows together. Subsequent groups of 12 reserve space within
the same horizontal viewport. As a group approaches the vertical viewport, the
table mounts its cells and keeps them available for selection when the reader
scrolls back. Footnote return anchors remain available even before a visit to
their rows. The table retains the intrinsic column widths for its current cells.
Resizing the reading column redistributes those widths across the available space.
A single rectangular background shades the table header across every column
and fills the row's height when a heading wraps. Cell borders mark the columns.

Code is unwrapped in a native horizontal code viewport. The viewport owns its
scroller and intrinsic content width so the tail remains reachable; the outer
page does not provide code scrolling. The document, native clip and copy action
retain the complete source. A stored reply containing obsolete commands is still
rendered literally; displaying text does not make those commands runnable.

The [Markdown view](../app/macos/Sources/Shared/PluginUI/Reading/NativeMarkdownView.swift)
composes [reading sections](../app/macos/Sources/Shared/PluginUI/Reading/NativeMarkdownReadingSections.swift),
[native text](../app/macos/Sources/Shared/PluginUI/Reading/NativeMarkdownText.swift)
[tables](../app/macos/Sources/Shared/PluginUI/Reading/NativeMarkdownTable.swift)
and the [code viewport](../app/macos/Sources/Shared/PluginUI/Reading/NativeMarkdownCodeViewport.swift).
The [source map](../app/macos/Sources/Shared/PluginUI/Reading/NativeMarkdownSourceMap.swift)
preserves byte positions during parsing.

## Admission and replacement

A parsed document and its readiness token publish together. Newer revisions,
including empty replacement, supersede pending parse results; disappearance
cancels the worker. Stable message/native host identity survives settlement and
optional detail-loader arrival. Complete replies appear only after settlement.

Read-only transcript TextKit views disable Writing Tools. Width/scale measurement
caches are bounded per input revision; native execution-link roots change only
when their actual attachment, selection, locale or appearance inputs change.
Action callbacks read their current owner rather than retaining obsolete closures.

The [native reading replay](../tools/verification/markdown-reading/native/README.md)
measures table entry and exercises scrolling, resize and footnote navigation.
The [parser benchmark](../tools/verification/markdown-reading/parser/README.md)
compares cold parses and their resulting presentation trees.
The [local sidebar replay](../tools/e2e/README.md#super-thread-reading-regression)
exercises scroll reversals and native selection in a referenced execution. The
[external reading benchmark](../tools/benchmarks/reading/README.md) observes
body checkpoints and scrolling with explicit capture bounds. Full syntax,
clipboard fidelity and physical frame pacing require separate evidence.
