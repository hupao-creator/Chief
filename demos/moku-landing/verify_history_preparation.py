"""Replay Chief history admission and publication in an unordered native window."""
import argparse
import json
from pathlib import Path
import subprocess
import sys

repo = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(repo / "tools/e2e"), str(repo / "tools/benchmarks"), str(repo / "tools/verification")]
from build import source_digest
from gate.runner import lease
from native_replay import NativeReplay
from report import sha256

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--output", required=True, type=Path)
args = parser.parse_args()
with lease():
    args.output.mkdir(parents=True, exist_ok=False)
    production = source_digest()
    collector = Path(__file__).with_name("HistoryPreparationReplay.swift")
    build = ["xcrun", "swift", "build", "--package-path", "app/macos", "-c", "release", "-Xswiftc", "-enable-testing"]
    subprocess.run(build, cwd=repo, check=True)
    if source_digest() != production:
        raise RuntimeError("Production sources changed during the build")
    replay = NativeReplay(repo, "HistoryPreparationReplay", "com.chief.history-preparation-replay", configuration="release")
    try:
        replay.compile([collector], extra_args=["-O"])
        (args.output / "source.json").write_text(json.dumps({
            "revision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=repo, text=True).strip(),
            "productionSourceSHA256": production, "collectorSHA256": sha256(collector),
            "executableSHA256": sha256(replay.executable), "build": build}, indent=2))
        # Direct execution keeps the process out of LaunchServices and starts in a private profile.
        with (args.output / "history-preparation.json").open("w") as result, (args.output / "stderr.log").open("w") as errors:
            subprocess.run([replay.executable], cwd=replay.workspace, stdout=result, stderr=errors, timeout=45, check=True)
    finally:
        replay.close()
