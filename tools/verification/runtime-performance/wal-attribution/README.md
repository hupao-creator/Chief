# Store WAL attribution

This macOS replay checks the [Store's development diagnostic](../../../../internal/core/store/README.md) against the SQLite WAL of a disposable, seeded profile. It runs the supplied development and quiet runtimes under the [loopback sandbox](../../pbt/headless/fixture/service.py) with the [deterministic Codex peer](../codex-writes/peer.py). Each runtime gets its own profile.

The first visit completes a Codex turn, changes a real Git worktree and saves a setting. The development writer stays open for a full minute so its interval appears before shutdown. On the second visit the same answer and setting must survive. An external SQLite writer holds a lock during a new settings save. The command must fail, preserve the revision, and succeed when retried. During each visit a pinned reader prevents WAL recycling. After stopping the writer, the verifier reads SQLite’s committed frame index, releases the pin and checks that a passive checkpoint transferred all counted frames before truncation.

The [incident collector](../../../diagnostics/incidents.py) must recover all counted pages from each development PID, match its final window to the clean-close marker, observe a fresh Store identity on reopen, identify the Git and Codex sources, report the rejected transaction as unknown and exclude the private fixture markers. The quiet runtime performs the workload without emitting storage diagnostics. Page payload is pages times the recorded database page size. Each committed WAL frame also has a 24-byte header. Neither figure measures the physical writes for a disk incident. This replay checks classification and completeness for its workload and has no latency threshold.

Build the supplied binaries in a coordinated, exclusive build window. These commands create the marked development standalone, an ordinary build at the same path shape, and a fixture seed.

```sh
out="$PWD/.build/wal-diagnostic"
mkdir -p "$out/dev/.build/go" "$out/plain/.build/go"
./scripts/go.sh build -trimpath -ldflags '-X github.com/hupao-creator/Chief/internal/platform/diagnostics.standaloneWALBuild=development' -o "$out/dev/.build/go/chief-runtime" ./cmd/chief-runtime
./scripts/go.sh build -trimpath -o "$out/plain/.build/go/chief-runtime" ./cmd/chief-runtime
./scripts/go.sh build -trimpath -o "$out/seed" ./tools/verification/local-http/seed
python3 -B tools/verification/runtime-performance/wal-attribution/run.py \
  --runtime "$out/dev/.build/go/chief-runtime" --quiet-runtime "$out/plain/.build/go/chief-runtime" \
  --seed "$out/seed" --output "$out/measurement"
```

The verifier acquires the [shared host lease](../../../benchmarks/gate/runner.py). Use a fresh output directory. Each PID has a raw unified-log capture and collector JSON. The summary records artifact hashes, the verifier checkout at startup, each development runtime’s own reported build revision and dirty flag, independent frame counts and checkpoint receipts. The fixture uses synthetic data and the supplied binaries’ normal authenticated HTTP interface.
