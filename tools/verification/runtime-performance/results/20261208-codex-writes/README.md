# Codex progress and SQLite WAL

On macOS 27.2.1 (26B131), three fresh profiles per build produced the following counts. Each measured interval contains 32 command deltas, 32 MCP progress frames and one command completion. Page size was 8,192 bytes. Every sample passed the running and reopened database content checks.

| Executable | Thread revisions, each sample | WAL frames, each sample | WAL bytes, each sample |
| --- | ---: | ---: | ---: |
| [Installed Alpha 13](alpha13.json), one sample | 65 | 268 | 2,201,888 |
| [Reference](baseline.json) | 65 | 268 | 2,201,888 |
| [Candidate](candidate.json) | 1 | 12 | 98,592 |

An additional run with the installed Alpha 13 runtime used the same fixture and temporary profile. Its bundle provenance reported source `a855185f4ed2f80cb048cea3d565025e07433289` with local changes. The raw executable digest identifies the sampled binary.

The reference and seed used a clean archive of `b285eafa9ee74d05db33cb09f8de4ee3f4df3390`. The candidate used the same archive plus the four Codex Go files below. Binaries were built with Go 1.27.3 on darwin/arm64 using `-trimpath`. The raw results identify the executables, seed, collector, peer and HTTP/service helpers by SHA-256. Builds and measurements held the host performance lease. The [replay and pair criterion](../../codex-writes/README.md) describe how to reproduce these counts.

| Candidate source under `internal/plugins/harness/codex` | Git blob |
| --- | --- |
| `events.go` | `b1c7f96d608566044d6b5649b7562ad99e821309` |
| `native.go` | `93ef19d9e4d9aa918a98106c1c8c838a434a8767` |
| `state.go` | `894251d79dd673a15407e9bd63e0a7ccf6da9355` |
| `transcript_replay.go` | `62b509f71cd6ecf4e788fee837d29bb4cb362383` |
