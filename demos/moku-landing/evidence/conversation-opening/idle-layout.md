# Idle preparation of Chief Bar history

The comparison uses the same 420 ms Overview expansion in both builds. Each arm opens the Bar five times from one fresh private workspace. The profile already contains 64 alternating messages, 31 inline execution links and a final reply taller than the viewport. The encoded page is 28,749 bytes. Overview shows 18 cards in a dark 1100 × 800 pt window. The Apple M1 Pro runs macOS 27.2.1 at 2× and up to 60 Hz with Reduce Motion and Reduce Transparency off.

The control uses production sources at `9cae37caf59a2397fc7c546923ba846e4fdfe025`. The candidate uses `28693027ef474f77253771b708e2bda858cc79e5`. Both use Swift 6.3.2, optimized testable production modules and identical timing collector files. The isolated control checkout took only the replay and measurement files from the candidate. The run uses the shared performance and native desktop locks. Build receipts identify the production sources, executables and collector files. [Raw samples and receipts](idle-layout-samples.json.gz)

## Displayed response

The clock starts just before posting AppKit's right mouse-down. ScreenCaptureKit samples the resting Bar and its opening in the bottom-center 720 × 200 output pixels. The first changed frame gives the response time. Vision locates the settled final line. The first frame matching at least 90% of its bright-pixel mask at the final position gives the readable time. Four reopens follow the first press, with dismissal and one idle second between visits.

| Visit | First changed frame, control / candidate (ms) | Last line readable, control / candidate (ms) |
| --- | ---: | ---: |
| First opening after idle | 328.4 / 136.1 | 521.4 / 311.9 |
| Reopen 1 | 301.0 / 132.9 | 505.8 / 312.8 |
| Reopen 2 | 285.7 / 133.0 | 495.2 / 307.7 |
| Reopen 3 | 282.4 / 133.9 | 475.9 / 313.6 |
| Reopen 4 | 284.7 / 132.4 | 473.7 / 320.9 |
| Median of the four reopens | 285.2 / 132.9 | 485.5 / 313.2 |

The native scroll view was fitted and already at the end before all five candidate presses. Each press showed the same instance. In the control each press mounted the reader on demand. These observations cover a local cached page and synthetic window-addressed input. Each arm supplies one first open and four reopens. A population percentile or latency budget requires a larger sample.

## Idle cost

| Before any history visit | Control | Candidate |
| --- | ---: | ---: |
| Physical footprint at the final idle sample | 59.6 MiB | 80.8 MiB |
| Process CPU from catalog installation to sample 2 | 0.562 s | 0.765 s |
| Process CPU, samples 2 to 7 | 0.123% of one core | 0.509% of one core |
| Elapsed time, samples 2 to 7 | 5.23 s | 5.24 s |
| Latest-page native scroll view | Absent | Mounted, 0 pt from end |

Samples use process-wide user plus system CPU from `getrusage` and physical footprint from `TASK_VM_INFO`. The first interval includes Overview startup and initial layout. The last five intervals estimate idle CPU as CPU time divided by elapsed time on one core. This short observation excludes minute-boundary date updates and long-session memory behavior.

## Interaction evidence

The Release interaction replay at `717842015c116904042f00f9857e4b1b8b9757f9` uses the same production source digest as the candidate benchmark. It starts with a separate 32-message private page. The commits after the benchmark change the settled screenshot collector and its evidence. Before any open it checks the native bottom gap, hit testing, responder and accessible tree. The first press must use the same scroll view and Core Animation layout receipt. While another key window holds the keyboard and Overview stays exposed, a same-ID edit earns a fresh commit on its mounted reader. A Control-click before the new preparation after a resize to 860 × 600 pt and a four-line draft reveals the corrected last line. When a second opaque window covers Overview, the speculative reader and its active latest-page subscription are released.

The mounted checks also cover compact Compose, late page delivery, earlier and newer pages, interrupted opening, scroll-back through a reply and resize, and reversals inside the fold. An anchored reversal keeps the old reader. A reversal 800 pt above the end installs a fresh latest reader. Vision found the expected final line inside the native clip in all eight captures. The measured bottom gap was 0 pt throughout. [Replay procedure](../../README.md#chief-bar-opening)

The separate send-refresh replay used the production Go Runtime, native Debug host and an isolated profile with a deterministic loopback provider. Panel and compact sends, an attachment rejection, retry and delayed replies produced seven distinct persisted messages. The reader stayed at the end during send and typing. The scroll offset while reading older text was 104.5 pt both before and after a new reply.

## Diagnostic runs

Earlier candidate runs lost a fitted reader during a zero-gap reversal, dropped the idle subscription after a complete fold, or left a press pending despite a mounted reader. Their receipts are retained with the matched measurements. The control lost foreground keyboard focus during one excluded measurement. The raw archive includes its error and idle samples. The final collector acquires the isolated window after starting ScreenCaptureKit and before recording the resting frames.

On this Mac with VoiceOver off, an in-process AX traversal of both production builds could omit all SwiftUI conversation controls while the earlier-page button was visibly drawn. With an external trusted AX client connected, the mounted replay checks the system tree when folded and when reading, then clicks the real page buttons. The AX client reads a single identified replay process and leaves the active responder alone. Speech output and physical switch navigation are outside this replay.

An earlier scrolled reversal at `6c3b5cfa` had a new native reader at the end but the mounted replay could not hit the visible transcript. A separate diagnostic on that revision observed both rapid reversals with its window active, key and exposed. The cause of the first miss remains unconfirmed. The production reader now checks ownership before publishing a fit, an anchor or a native commit after a visit changes.

A cold Control-click in `28693027` admitted a new visit with a fresh layout commit and a zero-point bottom gap. A screenshot scheduled from the press still caught the glass midway through its reveal, clipping the start of the last line. The settled interaction capture waits from the native commit and checks the panel’s presented hit region near its outer edges. The timing collector samples the entire reveal from mouse-down using the complete frames delivered by ScreenCaptureKit. [Partial-reveal capture](idle-layout-partial-reveal.png)

## Reproduce

From this worktree, run the following commands with fresh output directories. The system accessibility scenario requires a shell with macOS Accessibility access. The timing run uses Screen Recording access.

```sh
python3 demos/moku-landing/verify_header.py --conversation-opening --linked-page --system-accessibility --output .build/try-history-idle
python3 demos/moku-landing/verify_header.py --conversation-performance --linked-page --output .build/try-history-timing
```
