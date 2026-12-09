# External Overview rendering benchmark

The [UX gate](gate/UX.md) defines current paired startup, response, progress and
App resource budgets. [The common runner](gate/README.md) owns policy, identities,
confidence intervals, evidence and nonzero regression/blocked exits. The commands
below collect the wider standalone measurement scope; they do not certify a gate.
The [production canvas](../../app/macos/Sources/Host/Overview/README.md) fits cards to the window and scrolls horizontally when they overflow. Manual workspace zoom has no benchmark scenario.


This Python CLI runs against a **built, signed production Release `.app`**. It
builds only its independent macOS collectors and control app. It never imports product modules, reads Overview types or writes product
persistence. Copy this directory outside the repository to run it independently.
Python 3.10+, macOS 26 and Xcode 26 are required for live collection; offline analysis use the Python standard library on Linux or macOS.

The [Agent Thread reading extension](reading/README.md) shares these collectors,
public fixture/lifecycle boundaries and evidence contracts. It separately measures
existing-document entry, reopening, bidirectional scrolling and reading during
meaningful Agent output. Its workload varies single-reply length: 8 / 32 KiB by
default, with an explicitly selected 128 KiB stress workload.

The current scope is rendering under fixed total counts **5 / 10 / 20**, including
controlled body output through the native agent runtime.
There is **no layout score**, visible-card quota,
onscreen/offscreen attribution or occupancy comparison. These are complete-app
scenarios, not exclusive CPU attribution to a rendering module.

## Run

```sh
python3 tools/benchmarks/benchmark.py build --tools /private/tmp/overview-tools
python3 tools/benchmarks/benchmark.py calibrate \
  --tools /private/tmp/overview-tools --output /private/tmp/overview-controls
python3 tools/benchmarks/benchmark.py run \
  --app /absolute/path/Chief.app --tools /private/tmp/overview-tools \
  --capabilities /private/tmp/overview-controls \
  --output /private/tmp/overview-run --count 5 10 20 \
  --scenario first-render idle.completed idle.active pan body body.pan
python3 tools/benchmarks/benchmark.py analyze /private/tmp/overview-run/n-5/04-body
```

Outputs must be new directories. The runner owns a separate private short IPC
directory, so deep evidence paths cannot exceed the macOS Unix-socket limit.
It reuses that directory across startup reopening and removes it after owned
processes exit; failed cleanup retains the location in its receipt.
Live experiments need Screen Recording,
Accessibility and system input permission in the invoking context, an unlocked
visible desktop and exclusive use of the foreground window during each trial.
The default build/calibration/run path does not launch XCTest, Instruments,
`sudo`, or an authorization dialog. Read-only permission probes fail before
fixture launch if the invoking context lacks an existing desktop permission.
Both calibration and run retain `preflight.json` with the actual collector/build
identity. Missing permission also writes `blocked.json` and returns exit 2 before
starting a control or fixture App. No timing or resource value is emitted for
that attempt.
The CLI never changes Developer Tools authorization or system security settings.
No native XCTest hitch collector is configured. Reports retain native hitches
as unavailable; optical progress/stall estimates are not native frame-hitch metrics.
The collector records foreground loss, missed input deadlines and capture gaps.
Response/stasis estimates retain sampling bounds. A bound that straddles the
declared progress deadline is incomplete evidence; only a lower bound beyond
the deadline establishes overload. Missing recognized body checkpoints are an
observation gap, not proof that the content froze.
Do not run two GUI experiments together. Exit 2 means incomplete/unsupported
measurement, not a statistical performance regression. The current unprivileged
process sampler always exposes incomplete descendant/exit accounting.

`--mode minimal` collects resource/input observations without continuous capture
or hitches. It cannot prove responsiveness. Calibration includes an observed /
minimal control pair to expose probe cost; it does not subtract that cost from
product measurements. WindowServer/OS services are shared and not attributed to
the product. Source, collectors, App, Runtime and discovered helpers have
separate accounting roles.

All measured scenarios begin with the entire fixed card set **already existing**.
Fixture creation and metadata settling happen before timing; the provider requires
both its fixed title/body and its generated 📄 emoji before admitting a fixture. No timed scenario
creates/deletes cards or deliberately reveals them one at a time. First rendering
reopens the already-populated profile. Before/after public card IDs, titles and
counts are retained and checked; a changed set cannot produce a passing outcome.
Before timing, one public Accessibility observation locates an input point in a gap
outside exposed card/control rectangles. A separate system-wide AX hit-test
checks the selected point's complete ancestry, owner and unchanged window,
rejecting cards and interactive controls. A semantic canvas hit is accepted;
SwiftUI may instead return only full-window anonymous hosting groups under the
public `workspace` window. That specific bounded container chain is accepted
as a candidate inside the independently observed canvas bounds, not as proof
that a gesture was accepted. Unknown/smaller containers and other windows fail.
Virtualized cards need not all appear in the AX tree; the fixed existing card
set is checked separately through public fixture/UI identities. This is input preparation, not a
layout score or visible-card quota. Missing geometry or a blocked point cannot
be interpreted as a frozen canvas. First-render probes reuse geometry observed
before the restart. A public snapshot taken before collection supplies the
horizontal offset and range in window points. The fixed-pointer scroll probe
moves up to 120 points and returns. Matching title anchors must follow the
horizontal displacement and retain their height throughout the gesture. A
fully fitting layout must stay still and supplies no scroll latency sample.
The collector records the actual input and original frames. The measured
interval contains no semantic polling. The AppKit horizontal and wrong-axis
controls check that measurement; the SwiftUI and AppKit drag controls exercise
the drag collector used by older artifacts. On the product Overview, a physical two-finger
vertical swipe anywhere on the canvas steps through the choices displayed in the left column. Keep pan and tail probes horizontal. The
wrong-axis control exercises the collector against the control app. The
[workspace replay](../../demos/moku-landing/README.md#overview-bar-swipe-at-actual-size)
covers the product gesture.

## Scenarios and metrics

| Scenario | Work and evidence |
| --- | --- |
| `first-render` | Construct existing fixture outside measurement, join shutdown, launch a new App process; first recognizable title **and body**, then a scheduled interaction probe. An observed scroll response bounds usability when the layout has travel. |
| `idle.completed` | Completed tasks, no formal text/input traffic; tail navigation probes continued responsiveness. |
| `idle.active` | All tasks running at a gated local provider, no formal body packets; terminal reply and tail probe follow. |
| `pan` | Two phased OS horizontal pixel-scroll sequences at a fixed pointer position. Track title displacement through travel, reversal and settling. |
| `body` | Fixed active count, scripted reasoning chunks and completed progress messages through the native Harness; tail pan probe. |
| `body.pan` | Same source schedule during horizontal scrolling. |

Workspaces advertising the free-pan action use the mouse-drag probe. A measured
input change prevents pairing those results with horizontal-scroll results.

The default run selects all six scenarios. The signed startup and navigation gates require a scrolling layout and a full 120-point round trip. Standalone fitting layouts check for zero displacement and report no interaction time.

### Coverage by production path

| Overview task | Measurement and limits |
| --- | --- |
| Navigate the canvas or follow live Agent output | The [signed workloads](gate/UX.md) compare captured title displacement, response bounds and App resource samples. Standalone runs also cover idle and fitting layouts. Wheel injection has no trackpad momentum. |
| Resize a mixed grid | The [CPU probe](../verification/overview-performance/README.md) times the production window-size solver with tall, wide and single-cell footprints. It has no mounted-frame latency budget. |
| Switch directories with Super Thread covers | The [tag-space probe](../verification/tag-space/README.md) times selection, placement, activation and live cover readiness independently. Its recent Report fixtures stay outside idle grouping. |
| Render four running Agent cards among forty threads | The [foreground Release probe](../verification/overview-ci-performance/README.md) measures UI and Core CPU with fixed camera, visibility and source receipts. It sends no navigation input. |
| Group idle Super Threads or acknowledge unread results | The [collection properties](../verification/pbt/README.md) and [product interactions](../e2e/README.md) cover their respective state and reading contracts. The Agent-only optical workload does not isolate their latency. |

The [fixed-count observations](baselines/2026-11-13.md) and [badge material comparison](baselines/2026-11-14-emoji-badge-glass.md) retain their original collector, workload and failed drag trajectories. A horizontal-scroll comparison requires matched new samples from both artifacts.

Resource reports contain cumulative CPU deltas, single-core CPU percent,
**sampled** physical-footprint peaks and final samples for warmup, formal, tail
and whole observation. Peaks are not allocator maxima. Missing short-lived
children, reparenting uncertainty and absent exit CPU prevent a complete task
cost claim. Startup resource sampling starts immediately when the OS returns the
new launch owner, independently of window discovery/capture. It retains the
post-attachment interval separately. `startupApplication` reports cumulative App
CPU since the verified new process birth through the formal-end sample, its
actual timestamp and the sampled footprint peak; it does not invent a zero
pre-attachment memory peak or claim whole-process-tree launch cost.
The launch receipt checks birth against request/return wall times. Pre-attachment
pixels and hitches remain unobserved; the first captured content may be only a
left-censored upper bound. Reports retain these gaps.

`proc_pid_rusage` CPU counters are Mach absolute ticks. The native sampler
converts them with the host's timebase before emitting `cpuNS`. Every collector
build links the real sampler into a busy-process check against the independent
`CLOCK_PROCESS_CPUTIME_ID` clock and retains `cpu-clock-check.json` (also embedded
in `build.json`). This validates units, not a performance threshold or complete
descendant accounting. Collector identity and timebase are required measurement
metadata; datasets with different collector identities cannot be pooled. Data
without the CPU unit contract cannot support an absolute CPU comparison.
The observation declares `cpuTimeUnit: nanoseconds`; the analyzer withholds CPU
metrics when that declaration is absent or unsupported, retaining footprint data.

Pixels are sampled continuously at 5 Hz by default using ScreenCaptureKit's
screenshot API. Request/return timestamps bracket capture uncertainty; they are
**not WindowServer presentation timestamps or physical FPS**. PNG/OCR processing
cost belongs to the collector; OCR runs after collection. Raw screenshots remain
available for review. Business anchors can be any observable fixture card.
Absence of useful anchors is a measurement limitation, never a layout failure.

Native hitch collection is unavailable. Optical normal/frozen/wrong/delayed/stall
controls establish sampled pixel sensitivity only. No zero hitch value is
substituted for unavailable data, and optical progress is not physical FPS.

## Agent emoji badge material comparison

`compare-badge` runs the same signed artifact in flat → Liquid Glass → Liquid
Glass → flat order. It defaults to N=10 and the five steady-state scenarios
(`idle.completed`, `idle.active`, `pan`, `body`, `body.pan`), with 6 seconds of
warmup and an 8-second formal interval. It is an exploratory resource comparison,
not a statistical regression gate or a claim of complete benchmark capability.

```sh
python3 tools/benchmarks/benchmark.py compare-badge \
  --app /absolute/path/Chief.app --tools /private/tmp/overview-tools \
  --capabilities /private/tmp/overview-controls --output /private/tmp/badge-comparison \
  --count 10 --window-bounds 50 60 1280 820
```

The artifact must support `--benchmark-agent-emoji-badge flat|liquid-glass`
inside the isolated Overview scenario. Ordinary launches and the default
benchmark use the [theme-tinted Clear Agent card](../../app/macos/Sources/Host/Overview/README.md) and a 44pt glass emoji backdrop.
The ordinary clear glass backdrop uses the selected left tag's emoji tint
strength; the flat comparison keeps a neutral fill. Reduce Transparency blends that tint
into an opaque fill in the ordinary app.
Completed emoji badges use a pale green tint in glass mode and an opaque green
fill in flat mode. Both variants use the same card shell, Noto foreground, terminal
mark and running playback. Only Agent badges with an emoji participate.
Reduce Transparency selects opaque palette fills, so the external comparison
rejects runs with that setting enabled. The App writes its admitted material, PID and accessibility settings
to the public `benchmark-scenario.json` receipt before constructing the workspace.
The runner validates the receipt owner/material and seals a copy in each trial.
This is configuration evidence, not a frame-rate measurement.

`run --agent-emoji-badge` selects a single material. `--warmup-seconds` controls
steady-state settling; startup retains its separate timing. `--window-bounds`
requests explicit OS coordinates outside timing and requires exact observed
bounds. The badge comparison defaults to 1280×820 to exercise scrolling with ten cards.
First rendering retains the App's launch placement and is not in this comparison.

The JSON/Markdown summary retains each run's status and source path. Descriptive
App CPU and sampled memory differences require both orders, matching artifact,
CLI, display/window, accessibility and workload, successful product evidence and
complete App resource intervals. A declared helper disappearing may still leave
every App sample intact; it never makes whole-process accounting complete.
Missing App samples withhold the difference. Only those descendant/exit CPU and
native-hitch gaps may remain. Other failures or missing evidence withhold the
difference. Workload matching normalizes only the terminal result’s fixed-width
run nonce, retaining its byte budget and all other payload/timing fields; raw
evidence and result validation keep the actual nonce/hash.
Full comparison remains `not-comparable` (exit 2); no missing metric
is filled with zero. Raw frames check business progress, not pixel-style equality.

## Controlled fixed-count output

Public `moku:submit` invokes real `create_thread` tools through a deterministic
loopback Responses provider. Public `thread:follow-up` starts the fixed set of
active tasks. The framework records the **actually selected native CLI** path,
version and digest; it does not spoof a discovery version or claim an environment
variable pins discovery. Super Thread is paused using public settings with the
real revision. The loopback model settles Tag Agent requests without assigning
tags to this fixed-count workload. Tag filtering and the Agent `grep_threads`
capability are independent; no GUI conversation search or derived keyword index
is configured.

The App's explicit `--benchmark-scenario overview` entry requires the isolated
`--data-dir` and automation socket. It records onboarding completion before the
ordinary workspace is constructed, requests a 1280 × 820 window at a fixed
initial position and disables scene restoration for this explicit scenario. This scenario preparation is the only product
hook; the renderer and business data paths remain production paths.

Each active case admits one execution per existing card before timing. Titles
stay stable, the task stays running through output, and it completes once at
the end. A completed commentary message is not a completed task. Usage is sent
only in the final response, using fixed protocol-fixture values; it is neither
a high-frequency input nor a measurement of real token consumption. Actual load
is recorded as source bytes/messages. No completion-status or title toggling
is a rendering workload. Returning from a Thread to Overview is outside this suite.

Text describes inspecting settings, checking response and cancellation behavior,
comparing results and preparing review notes. The default `--pacing sparse`
sends 2 reasoning packets/s/card: with 64-byte chunks and 512-byte messages this
means one progress-message boundary every 4 seconds in an 8-second window.
Each card has a deterministic phase within one packet interval, so independent
tasks do not all flush at the same artificial instant. Changing N preserves
every card's packet/byte budget. No card creation or staggered card appearance
is involved.

`--pacing sustained` (8 packets/s/card) and `--pacing burst` (the same bytes in
20 packets/s bursts) are explicit **stress loads**, not the default.
`--chunk-bytes` and `--message-bytes` are retained in plans. All rates are
controlled synthetic inputs, not frequencies certified from production traces.
Workload schedule version 2 records load kind and per-card timing. Comparisons
require explicit matching schedule/collector identity; incompatible workloads are not pooled.

Absolute deadlines drive output independently of UI responsiveness. The source
ledger records intended and actual sends, bytes, payload hashes and every card's
completion. Progress messages finish at the declared message boundaries without
ending the task; their bytes and send times and the terminal messages are recorded separately from reasoning
chunks. Visible CHECK markers identify those boundaries. App
coalescing and excerpt clipping are allowed; a frame per fragment is not
required. Checkpoint latency is source-flush to captured appearance, including
transport, model projection and rendering—not a renderer-only timer. Final
public execution IDs, terminal results and stable titles provide a separate
business oracle. A single immediate post-window observation checks that work
finished within the declared catch-up tail; a later eventual result cannot erase
backlog beyond that boundary. Full semantic snapshots are not polled during timed windows.
Moku can preempt its own telemetry responses when new lifecycle notifications
arrive. Those control-request disconnects are retained separately. Card/metadata
transport errors and missing planned body delivery still invalidate the run.

## Evidence and status

Each trial retains its plan, process identities, input/source ledgers, phased OS
samples, PNGs, OCR, clock brackets, public outcome, cleanup and hitch result.
SHA-256 manifests detect edits or missing evidence; they authenticate neither the
host nor third-party authors. Analysis never reseals evidence. Preparation and
source failures retain their error and do not seed later supposedly comparable
trials. Profile/provider artifacts are private synthetic data and are retained
locally; do not publish native profiles or Runtime connection tokens.

Reports separate **measurement** (`valid`, `invalid`, `incomplete`, `unsupported`),
**product** (`passed`, `unknown`, `overloaded`, `wrong-result`, `timeout`, `crash`)
and **comparison**. A terminal business result does not prove smooth rendering.
Offline analysis re-evaluates the retained calibration controls against the
collector/toolchain/OS identity instead of trusting capability booleans. A passing
product observation requires established pixel sensitivity; observed motion with
incorrect displacement is reported separately from an actual progress stall.
Incomplete measurements cannot produce a passing comparison. The standalone summaries make no regression judgment or physical FPS, energy
or GPU claim. The paired UX adapter judges only its documented narrower metrics
and propagates capture uncertainty; incomplete whole-task accounting stays visible.

The [measurement reports](baselines/) retain source/collector/artifact identities,
raw-data links, failed preparations and capability limits. Their metrics describe
only those artifacts; they do not certify current rendering or a regression gate.
Local archive locations in public summaries are relative to the measurement
checkout. The raw archives stay with the collector.

## Verification boundary

`calibrate` retains independent normal/frozen/wrong/delayed-motion, main-thread-stall,
SwiftUI drag, horizontal scroll, wrong-axis and short-lived-child controls to establish collector capability.
CLI-level PBT/e2e exercises the current performance gate. Native hitches have no
validated collector.
Signed production GUI experiments remain local because CI has no production
signing credentials. See [verification policy](../../scripts/ci/verification-policy.md).

The `overview-ci-performance` and
[Overview performance probes](../verification/overview-performance/README.md)
remain diagnostics with separate baselines. Do not pool their results with these
external measurements. [Implementation references](REFERENCES.md) document the
pinned Swift open-source projects and the practices adopted here.
