"""Replay a product rule against the current SwiftPM debug build in an isolated profile."""
import argparse
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT))
from tools.benchmarks.gate.runner import lease
from tools.benchmarks.gate.ux import native_lease
from tools.verification.native_replay import NativeReplay


def run(scenario):
    replay = NativeReplay(ROOT, "Chief" + scenario, "local.chief.product-rules")
    replay.compile([Path(__file__).with_name(scenario + ".swift")], extra_args=["-package-name", "macos"])
    env = dict(os.environ, HOME=str(replay.workspace), CFFIXED_USER_HOME=str(replay.workspace))
    subprocess.run([replay.executable], cwd=replay.workspace, env=env, timeout=90, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scenario", choices=["TagCatalog", "OpenCodeEmail"])
    args = parser.parse_args()
    with lease(), native_lease():
        run(args.scenario)


if __name__ == "__main__":
    main()
