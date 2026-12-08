# Codex activity progress writes

The [collector](run.py) starts a supplied `chief-runtime` with a disposable, seeded SQLite profile and the [headless fixture's loopback sandbox](../../pbt/headless/fixture/service.py). An authenticated `thread:follow-up` starts the ordinary Codex execution. A [deterministic stdio peer](peer.py) supplies the native app-server frames for that execution. See the [Codex adapter contract](../../../../internal/plugins/harness/codex/README.md) for the durable boundaries.

The collector observes admission and waits for a 24,576-byte assistant prefix and two running activities. Before the prefix, three groups of four retryable native errors are separated by one MCP progress message and one command output delta. The five-consecutive-retry limit would fail the turn if either kind failed to clear recovery. This exercises the retry count, not the elapsed-time deadline.

During the measured interval the peer sends 32 pairs of command output and MCP progress notifications, then completes the command. The candidate must advance the target Thread revision exactly once and persist the native completion's printable output. The peer then completes the MCP tool and returns an authoritative final answer. The collector checks all three results while the Runtime is active and after graceful shutdown and database reopen.

One pinned SQLite transaction prevents WAL recycling during the interval. At each boundary, the collector checks both copies of the wal-index header and verifies the WAL salts match. It multiplies the increase in committed frame count by the page size plus the 24-byte frame header. The WAL includes all writes to this isolated profile. The independent target Thread revision identifies commits affecting this Thread. Filesystem writeback, physical device writes and GUI latency are outside the measurement.

Build both binaries from the respective source trees with `./scripts/go.sh build -trimpath -o "$OUT/runtime" ./cmd/chief-runtime`. Build the common seed with `./scripts/go.sh build -trimpath -o "$OUT/seed" ./tools/verification/local-http/seed`. Take the [shared host lease](../../../benchmarks/gate/runner.py) across builds and samples. Run from the repository root.

```sh
replay=tools/verification/runtime-performance/codex-writes/run.py
python3 -B "$replay" "$BASE/runtime" "$OUT/seed" > "$OUT/baseline.json"
python3 -B "$replay" "$AFTER/runtime" "$OUT/seed" --baseline-results "$OUT/baseline.json" > "$OUT/candidate.json"
```

The paired comparison requires matching collectors, peer, seed, platform, page size, inputs and outcome. Each reference sample must reproduce excess commits, and each candidate sample must record one Thread commit and fewer WAL bytes. This relative criterion applies to the bounded workload. [Recorded observations](../results/20261208-codex-writes/README.md)
