# Time to prepare the latest Chief history page

These measurements use the production page subscription, message decoder, history reader and native entrance at local main `966535f9`. The collector admits idle demand in an already mounted host. Its endpoint requires a native layout receipt for the same reader that reported the fitted latest page at the end. The window stays off screen and never accepts input. [Samples, collector sources and build identity](history-preparation-samples.zip)

## Workloads and elapsed time

A short page contains four one-line Chinese messages. The medium page contains 24 alternating messages with one to three paragraphs and four execution links. The long page fills the 64-row page limit, contains 31 execution links and ends with a 15-paragraph reply. These are synthetic workloads. Their relative frequency in user profiles is unknown.

All numbers below are wall milliseconds, shown as median (min–max) across 12 fresh processes per workload. A private profile already contains the page. The Swift/JSON data path has warmed before the first native reader mounts in each process. The 560-point reader has a 550-point height limit. The collector samples a hidden NSHostingView on the main run loop at 3 ms intervals and asks it to lay out. Each process observes its own initial native fit. Host scheduling and the sampling interval affect the observed times.

| Page | Encoded bytes | Eligible to ready event | Ready event to anchored native commit | Eligible to anchored native commit |
| --- | ---: | ---: | ---: | ---: |
| short | 421 | 514.4 (512.5–538.3) | 38.5 (36.6–53.0) | 555.5 (549.8–591.3) |
| medium | 6955 | 515.9 (511.2–527.5) | 161.8 (152.4–183.4) | 677.4 (667.1–699.3) |
| long | 27748 | 516.1 (514.8–532.6) | 281.9 (270.1–294.9) | 798.3 (786.3–817.3) |

Eligibility starts the production 500 ms cancellable delay. The first interval includes that delay, task scheduling, the mount and the time until a separate subscriber observes the ready event. The second interval includes overlapping decode, native text and scroll work, run-loop scheduling, the entrance transaction and observation of the fitted receipt. It measures an elapsed interval. Component medians need not sum to the median end-to-end time.

| Page | Ready event to first fitted latest end, ms | Fitted latest end to observed commit, ms | Process CPU during the entire preparation interval, ms |
| --- | ---: | ---: | ---: |
| short | 24.8 (23.9–38.7) | 13.7 (12.2–18.1) | 71.2 (62.9–106.3) |
| medium | 115.1 (107.9–135.5) | 47.1 (41.2–54.5) | 177.4 (169.0–199.4) |
| long | 206.0 (192.9–217.3) | 76.8 (72.4–78.8) | 272.2 (264.1–296.3) |

CPU is user plus system time for the complete collector process, including its polling and AppKit work. Sampling ends while the prepared history is still hidden.

## Isolated data stages

Each process also makes 12 new offline subscriptions and decodes each result through the production page decoder. The first read in each of 12 processes measures process-cold use. The other 132 reads per workload reuse a warm process. Every iteration releases its handle. Fixture creation and cache writes finish before timing, so OS file-cache pages may be warm even on the first read. Read-to-ready includes observer registration, profile cache file access, JSON parsing and delivery. Decoding includes validation and conversion of each row and preparation of its message text and links.

| Page | Process-cold read-to-ready, ms | Process-cold decode, ms | Warm read-to-ready, ms | Warm decode, ms |
| --- | ---: | ---: | ---: | ---: |
| short | 0.72 (0.64–1.04) | 0.06 (0.06–0.22) | 0.18 (0.15–0.39) | 0.03 (0.03–0.05) |
| medium | 0.80 (0.71–0.90) | 2.33 (2.22–2.70) | 0.28 (0.22–0.48) | 0.83 (0.77–1.02) |
| long | 1.03 (0.87–4.25) | 5.17 (5.11–7.34) | 0.52 (0.37–4.45) | 3.56 (3.41–4.19) |

A separate headless Go benchmark calls the production Runtime `ReadThreadContent` against a private SQLite profile containing the same message/length/link pattern. Each full read requests a page without a known revision. It then repeats the request with the matching revision and checks that the Runtime returns no page. The table gives first-call time and median (min–max) for the remaining 47 calls per shape, in microseconds. The full-read column includes projection from stored audit rows and assembly of the JSON page. The server and native experiments run separately.

| Rows | First full projection, µs | Warm full projection, µs | Warm matching revision, µs |
| --- | ---: | ---: | ---: |
| 4 | 229.2 | 9.75 (8.50–17.12) | 0.58 (0.54–1.75) |
| 24 | 146.3 | 72.04 (62.71–274.42) | 0.71 (0.58–52.38) |
| 64 | 683.7 | 263.21 (237.25–666.83) | 0.96 (0.75–4.54) |

## Scope

Apple M1 Pro, macOS 27.2.1 arm64, Swift 6.3.2 Release with testable imports. The Go executable uses the repository's pinned Go toolchain. Sampling held the shared performance lease. The native fixture supplies the eligibility signal and measures the real reader after admission. Live HTTP/stream latency, composition with the entire visible Overview, screen presentation, system accessibility and a truly cold filesystem are outside this measurement. The sample ranges describe this machine and fixture.

The archive retains raw milliseconds per native launch, raw microseconds per Runtime call, compiler and source identities, the native collector and the Go benchmark overlay. To repeat, unpack the archive outside a clean baseline checkout and run `python3 repeat.py /path/to/baseline /path/to/new-output` from the unpacked directory. The [headless regression replay](../../verify_history_preparation.py) checks subscription and native reader identities independently of timing.
