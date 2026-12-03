# Claude frame writes

The replay starts a supplied `chief-runtime` executable with a fresh home and profile. It seeds an empty ordinary Claude Thread, sends a real HTTP `thread:follow-up`, and supplies deterministic Claude stream-json frames through a local stdin/stdout peer. The production [Claude adapter](../../../../internal/plugins/harness/claude/README.md), [session commit](../../../../internal/core/runtime/threads.go) and [SQLite Store](../../../../internal/core/store/README.md) perform the work. The peer pauses at each observation boundary.

1. After the command acknowledges admission, read the matching execution ID, prompt and running state through a second SQLite connection.
2. Deliver a 196,608-byte text delta. Wait until the complete prefix has been committed while the execution is still running.
3. Deliver 64 repetitions of three frames. A `diff_update` has no Claude reader representation, the background-task snapshot repeats the already committed empty list, and a Hook progress notification leaves the reader state unchanged. Follow them with one real `hook_started`. The fixture expects one new target Thread revision across this burst.
4. Finish the Hook, deliver a final text delta and settle the execution. Compare the full reply and Hook status in the terminal state and after a graceful Runtime exit and database reopen.

The [collector](run.py) reads the committed WAL frame index at each boundary. A pinned read transaction holds one snapshot throughout the workload. The two copies of the wal-index header must agree, and its salt must match the WAL file. Per-burst WAL bytes are the frame-count increase times the page size plus each 24-byte frame header. These counters include concurrent writes to the same profile, so the separate target Thread revision is the transaction count attributable to that Thread. Checkpoint writes to the database, filesystem writeback, process CPU, historical native frame mix, GUI latency and device writes are outside this measurement.

Build the [seed](../../local-http/seed/main.go) once and each runtime from its source revision. On the shared host run builds and samples serially under the [performance lease](../../../benchmarks/gate/runner.py). The following example starts at repository root and takes the lease for both build commands and the three fresh-profile samples. To check an installed runtime, pass its absolute path in place of `out / "runtime"` to the collector.

```sh
python3 - <<'PY'
from pathlib import Path
import subprocess
import tempfile
from tools.benchmarks.gate.runner import lease

out = Path(tempfile.mkdtemp(prefix="chief-claude-write-build-"))
with lease():
    for target, name in [("./cmd/chief-runtime", "runtime"), ("./tools/verification/local-http/seed", "seed")]:
        subprocess.run(["./scripts/go.sh", "build", "-trimpath", "-o", out / name, target], check=True)
    subprocess.run(["python3", "-B", "tools/verification/runtime-performance/claude-writes/run.py",
                    out / "runtime", out / "seed"], check=True)
PY
```

Use `python3 -B tools/verification/runtime-performance/claude-writes/compare.py baseline.json candidate.json` to evaluate paired runs. The [pair check](compare.py) requires identical input and result digests, one target Thread revision for the changed Hook on the candidate, and a decrease in committed WAL bytes in every pair. The comparison measures write traffic for this input and supplies no absolute latency or UX budget.

[Recorded paired samples](../results/20261203-claude-writes/README.md)
