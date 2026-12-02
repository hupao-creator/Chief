# Overview internal CPU probe

This probe links optimized production objects and creates synthetic catalog data
in an isolated temporary profile. It launches no GUI, Runtime, provider or model.
The producer supplies fixed completed snapshots; no running/completed/title
oscillation is a rendering workload. The standalone [external benchmark](../../benchmarks/README.md)
measures complete-app fixed-count rendering instead.

```sh
python3 tools/verification/overview-performance/run.py build --label baseline
python3 tools/verification/overview-performance/run.py build --label candidate
python3 tools/verification/overview-performance/run.py measure --labels baseline,candidate --output /private/tmp/overview-cpu --repetitions 5
```

The builder links current Release objects with `-enable-testing` to expose
internal types; it does not create or run a Swift test target. The driver keeps
binary/source identity, copies the production UI resource bundle beside each probe, and verifies its digest before sampling. Finish both
builds before measurement. AB/BA repetitions use fresh processes, retaining raw
samples, environment and process-load observations. Preparation/output are
outside the timed operations; native scheduling and background work remain
measurement limitations.

Catalogs distribute tagged tasks round-robin across ten directories; initial admission and reset project the first available directory.
The current workload covers fresh model admission, unchanged catalog admission,
projection/reconciliation, filters and the production window-size layout entry. Initial layout and resize include window margins and horizontal fitting. The mixed resize workload alternates 900pt and 1440pt widths with two tall reports, two wide tasks and one single-cell task. It times packing and filling interior openings. Mounted tag selection and WebKit cover readiness have a [separate probe](../tag-space/README.md). It uses three
untimed warmups and repeated operations. Monotonic elapsed latency is not
rendered frame time; process CPU is recorded separately. No performance
regression threshold or visible-frame/correctness gate is configured here.

[Recorded results](RESULTS.md) and their source manifests describe only their
identified builds. Baseline revisions must exist locally and be compatible with
the same fixture. Do not pool them with external rendering/CI measurements.

## Shared reading on window focus

Run the optimized probe against 5,000 completed Agent tasks and ten directories.
The workload selects a semantic tag. In `peer` mode a second preferences object
acknowledges a new task version before every foreground event. In `stable` mode
the saved receipts stay unchanged.

```sh
.build/overview-performance/candidate/probe shared-reading stable /private/tmp/focus-stable.json
.build/overview-performance/candidate/probe shared-reading peer /private/tmp/focus-peer.json
```

Each fresh process warms up three times and retains 25 samples. `dispatchNs`
times the foreground call. `convergenceNs` includes waiting for the total unread
badge count to match the saved receipts. Each sample retains that observed count.
A stale count fails the process after three seconds. Both timings use monotonic
nanoseconds and measure model work. The mounted three-client replay covers the
window, report and contended-writer interactions. [Shared reading replay](../../e2e/overview_shared_reading.py)

The [paired raw samples](evidence/shared-reading-focus.json) compare
`a06b8416` and `cfb461dc` on the same host. Five fresh processes per
build and scenario give 125 measured foreground events. P95 uses the nearest
rank across all samples. Both builds reached the expected badge count on every event.

| Scenario | a06b8416 dispatch p95 | cfb461dc dispatch p95 | a06b8416 badge p95 | cfb461dc badge p95 |
| --- | ---: | ---: | ---: | ---: |
| Stable focus | 0.102 ms | 0.049 ms | 0.103 ms | 0.050 ms |
| Peer marked one task read | 4.786 ms | 0.075 ms | 4.788 ms | 4.047 ms |
