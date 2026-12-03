# Claude frame writes on macOS arm64

A deterministic stream-json peer sent 192 frames that left the accepted session snapshot unchanged, then started one Hook. It released that burst only after a second SQLite connection saw the 196,608-byte streamed prefix. Each sample ran the actual Runtime and Claude adapter in a new temporary home/profile. The collector checked durable admission, the live prefix, the live Hook, final reply and Hook status, then reopened the database after a graceful exit. All nine samples reached these stages with the same final reply digest.

| Runtime | Samples | Target Thread revision increments | Store revision increments | Committed WAL frames | WAL frame bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Installed Alpha 10, source `a07e1caa` | 3 | 193 | 195 | 634 | 5,208,944 |
| Source baseline `661ea796` | 3 | 193 | 195 | 634 | 5,208,944 |
| Candidate with idempotent snapshot commit | 3 | 1 | 3 | 33 | 271,128 |

Every sample in each row returned the displayed values. The candidate reduced the burst's WAL frame bytes by 94.79%. Its one target Thread update persisted the new Hook. The 33 frames include every transaction in that isolated profile during the burst, including the other two Store revisions. A growing or otherwise changed session can still generate multiple rewritten pages. The historical Alpha disk-write report does not retain a trace of individual Claude frames or per-Thread writes, so this replay establishes a reproducible contributor and gives no allocation of the incident's cumulative disk usage.

**Measurement identity.** macOS 27.2.1 (26B131), arm64, 8,192-byte WAL pages, 24-byte frame headers. The local builds used Go 1.27.3 with `-trimpath`. The Python observer used SQLite 3.49.1. Runtime, peer, seed and collector SHA-256 values and pre/post stage counts are included in each raw result. The shared HTTP helper SHA-256 was `b3c10b576f843d082e346795bcd9fdff2a8bc3499830890b5a7307d7afa6f2ff`. Builds and samples held the common host performance lock, and each process exited before the next sample.

- [Alpha 10 samples](alpha10.json) used the signed file already installed at `/Applications/Chief Alpha.app/Contents/MacOS/chief-runtime`. The shipped provenance identifies clean source `a07e1caa1ca2495f95175ac1488d69379ca007e7`. The collector passed an isolated `--data-dir` and process environment.
- [Baseline samples](before.json) used a `git archive` of `661ea7962c50020cb2a3a0842b46a7b94b9f7026`. The common seed came from this archive.
- [Candidate samples](after.json) used that source plus the session commit fix in `internal/core/runtime/threads.go`, Git blob `762777c0c0d3f53ce035144cea9561940f8f02ca`, SHA-256 `d572395fc1daa61f1b79eaeb5020a77727856fac5e55b42b2a06b0c2c6e622e3`. The build also includes the SessionStore contract comment in Git blob `2e2ccb4f2503ed5d4010ef7b1ff12a1373bead5b` of `internal/core/plugin/harness.go`. The executable identity is recorded separately from the source.

The [collector and invocation](../../claude-writes/README.md) define the workload and units. The [pair check](../../claude-writes/compare.py) requires matching inputs and outcomes, exactly one target Thread revision on the candidate, and lower WAL bytes in each pair. These relative criteria apply only to this workload. They provide no calibrated UX budget or device endurance measurement.

```sh
cd tools/verification/runtime-performance/results/20261203-claude-writes
python3 -B ../../claude-writes/compare.py before.json after.json
python3 -B ../../claude-writes/compare.py alpha10.json after.json
```
