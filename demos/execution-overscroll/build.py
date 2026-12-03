"""Build the standalone preview. --replay checks a background demo window."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT))
from tools.benchmarks.gate.runner import lease
from tools.benchmarks.gate.ux import native_lease
from tools.verification.native_replay import NativeReplay

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--skip-build", action="store_true", help="Reuse this worktree's production debug objects")
parser.add_argument("--replay", action="store_true")
args = parser.parse_args()
out = ROOT / ".build/execution-overscroll"
out.mkdir(parents=True, exist_ok=True)
with lease(), native_lease():
    if not args.skip_build:
        subprocess.run(["xcrun", "swift", "build", "--package-path", str(ROOT / "app/macos"),
                        "--product", "Chief"], check=True)
    stage = NativeReplay(ROOT, "ExecutionOverscroll", "dev.chief.demo.execution-overscroll")
    try:
        stage.compile(sorted(HERE.glob("*.swift")))
        if args.replay:
            evidence = Path(tempfile.mkdtemp(prefix="replay-", dir=out))
            print(f"Window evidence: {evidence}", flush=True)
            stage.manifest["sourceRevision"] = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
            stage.manifest["sourceDirty"] = bool(subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT, text=True))
            stage.manifest["productionBuildReused"] = args.skip_build
            status = stage.run(["--replay"], launch_services=False, timeout=90)
            stage.export(evidence)
            for name in ("failure.txt", "report-failure.txt"):
                failure = stage.workspace / "evidence" / name
                if failure.exists():
                    raise RuntimeError(failure.read_text())
            if status or not all((stage.workspace / "evidence" / name).is_file() for name in ("replay.json", "report-replay.json", "single-source-replay.json")):
                raise RuntimeError(f"Replay did not finish. See {evidence}/stdout.log")
        # Keep a running preview intact when delivering another iteration.
        fingerprint = hashlib.sha256(stage.executable.read_bytes()).hexdigest()[:12]
        folder = out / fingerprint
        folder.mkdir(exist_ok=True)
        app = folder / stage.application.name
        subprocess.run(["/usr/bin/ditto", str(stage.application), str(app)], check=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
        print(app)
    finally:
        stage.close()
