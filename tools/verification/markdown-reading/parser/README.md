# Execution Markdown parser benchmark

This local benchmark measures the cold parse of a settled execution reply.
It calls the production parser directly, bypassing its actor cache. The
[Markdown contract](../../../../design/markdown.md) defines the presentation
tree and source identity that the reader consumes.

Build the production Release dependencies first. The same object files,
toolchain, optimization flags and collector are used for both sides. Supply a
new output directory. The runner acquires the performance and native leases
before building and sampling.

```sh
xcrun swift build -c release --package-path app/macos --product Chief
python3 tools/verification/markdown-reading/parser/run.py \
  --baseline 40bac54c --output /private/tmp/chief-parser-comparison
```

`--build-dir` can select an existing SwiftPM Release build with compatible
dependencies. Each binary includes its own parser, source map and model. The
manifest identifies the baseline commit, candidate parent, source hashes,
collector, binaries and shared dependency objects.

The collector warms each fixture once, then times five independent parses by
monotonic clock. Sizes cover 512–2,048 bytes of unbroken ASCII, ordinary prose
and fenced text, and 32–256 lines of lazy or indented footnote continuation.
Output checks compare the full Swift presentation tree, including text bytes,
spans, destinations, block order and nesting. A separate timed workload mixes
release-review prose, tables, code fences, links and footnotes in one execution
reply. A mismatch fails the comparison. The result
covers these fixtures and the isolated parser. Window opening, AppKit layout,
cache contention and display frame pacing require separate measurements.

## Retained measurement

On Apple M1 Pro and macOS 27.2.1, the parser sources from `40bac54c` and
`d65b2241` produced identical tree digests for all 18 workloads. The table
gives the median elapsed milliseconds from five samples per binary. All sizes
refer to the input fixture. [Build and source identities](results/20261203/manifest.json)

| Workload | `40bac54c` | `d65b2241` |
| --- | ---: | ---: |
| 512-byte unbroken ASCII | 3.866 | 0.206 |
| 1,024-byte unbroken ASCII | 14.634 | 0.385 |
| 2,048-byte unbroken ASCII | 59.117 | 0.802 |
| 64 lazy footnote lines | 7.238 | 2.970 |
| 128 lazy footnote lines | 22.334 | 4.890 |
| 256 lazy footnote lines | 74.122 | 10.377 |
| 11,455-byte mixed execution review | 8.487 | 7.795 |
| 32 indented footnote lines | 1.422 | 1.671 |
| Fence containing 2,048 ASCII bytes | 0.342 | 0.343 |

The last two workloads had higher medians. The other 16 had lower medians in
this run. A sequential five-sample comparison provides a local diagnostic
without a statistical regression threshold. The full samples retain the
controls, input identities and output tree fingerprints.
[Baseline](results/20261203/baseline.json) · [Candidate](results/20261203/candidate.json)
