# Execution Markdown component replay

Run on macOS with the project Xcode toolchain and an available desktop verification slot.

```sh
python3 -B tools/verification/markdown-reading/native/run.py --output /private/tmp/markdown-reading-candidate
python3 -B tools/verification/markdown-reading/native/run.py --source-tree /path/to/baseline --baseline --output /private/tmp/markdown-reading-baseline
```

The runner holds the shared performance and desktop leases, builds the selected checkout’s Release `ChiefPluginUI` target and stages it with NativeReplay. An accessory window outside the visible desktop mounts the production `HarnessMessageTimeline` with one settled `NativeMarkdownView` row. The timeline supplies the vertical viewport and reading width.

Each visit uses a distinct four-column table. After a two-row warm-up the fixture alternates 24 and 96 body rows for three observations of each size. The interval starts just before setting the hosting view’s root and ends when the header and first file cell both intersect the viewport. The runner counts mounted native text views and checks whether the last file cell is already mounted at that instant. At 96 rows the candidate must mount fewer than half the table’s 388 cells and defer the last row. Baseline observation records the same endpoint and budget result. The interval includes parse, layout, main run-loop delivery and collector traversal. It measures neither displayed pixels nor physical frame pacing.

The interaction replay scrolls the four-column table to its last row and back, narrows a separate twelve-column table to test wrapping and horizontal travel, and follows a footnote to and from its initially distant reference. An 84-block mixed-script document checks deferred sections, reversal, selection retention and reaching the end after narrowing. Inputs drive AppKit clip views, TextKit selection and the text delegate’s link action in the mounted hierarchy. Physical pointer gestures, the system pasteboard, signed-app navigation, RSS and display hitches require separate evidence. [Markdown rendering contract](../../../../design/markdown.md) · [External reading benchmark](../../../benchmarks/reading/README.md)

Use a fresh output directory for each run. `report.json` records the subject revision and production Swift/manifest digest, collector/executable digests, raw timings, view counts and individual checks. The sample size describes this workload and machine.

## Recorded component observations

The [baseline sample](results/baseline.json) exercised `35f06f6c` and the [candidate sample](results/candidate.json) exercised `d65b2241` on the same Apple M1 Pro with identical collector and fixture digests. The window was 640 × 560 pt at entry. Each body-row count excludes the header.

| Body rows × columns | Baseline views at first visible row | Candidate views | Baseline first visible, median (range) | Candidate first visible, median (range) |
| --- | ---: | ---: | ---: | ---: |
| 24 × 4 | 100 | 100 | 146 ms (130–180) | 127 ms (119–134) |
| 96 × 4 | 388 | 144 | 512 ms (490–521) | 175 ms (165–179) |

The 96-row baseline mounted the last row on entry in all three samples. The candidate deferred it in all three, then reached the last row and column during scrolling. All 22 entry and interaction checks passed on each subject. Both recorded a 135 pt horizontal range at 310 pt window width, with the wrapped text view growing from 130 pt to 670 pt. These three samples per size support a component comparison on this machine. The [signed-app UX gate](../../../benchmarks/gate/UX.md) uses its own workloads and collectors.
