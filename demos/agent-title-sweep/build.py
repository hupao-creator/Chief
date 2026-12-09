"""Build the native title sweep preview against the Overview card components."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys

source = Path(__file__).resolve().parent
repo = source.parents[1]
sys.path.insert(0, str(repo))
from tools.benchmarks.gate.runner import lease
from tools.benchmarks.gate.ux import native_lease
from tools.verification.native_replay import NativeReplay

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--open", action="store_true", help="Open the interactive window after building")
parser.add_argument("--capture", action="store_true", help="Record the demo window in dark, light and idle states")
parser.add_argument("--skip-build", action="store_true", help="Reuse native modules built in this checkout")
options = parser.parse_args()
modules = ("ChiefHarnessCodex", "ChiefPluginUI", "ChiefPluginAPI", "ChiefCore",
           "Markdown", "CAtomic", "cmark_gfm", "cmark_gfm_extensions")
output = repo / ".build/agent-title-sweep"
output.mkdir(parents=True, exist_ok=True)
with lease(), native_lease():
    if not options.skip_build:
        subprocess.run(["xcrun", "swift", "build", "--build-system", "native", "--package-path", str(repo / "app/macos"),
                        "--target", "ChiefHarnessCodex", "-j", "6"], check=True)
    replay = NativeReplay(repo, "AgentTitleSweepDemo", "dev.chief.demo.agent-title-sweep", target_modules=modules)
    try:
        replay.compile([source.parent / "running-emoji-badge/DemoAgentCard.swift", *sorted(source.glob("*.swift"))],
                       extra_args=["-Xlinker", "-dead_strip"])
        app = output / replay.application.name
        subprocess.run(["ditto", replay.application, app], check=True)
        print(app, flush=True)
        if options.capture:
            status = replay.run(["--capture"], timeout=30)
            if status:
                raise RuntimeError((replay.root / "stderr.log").read_text())
            video = output / "preview.mp4"
            shutil.copy2(replay.workspace / video.name, video)
            print(video, flush=True)
    finally:
        replay.close()
if options.open:
    subprocess.run(["open", "-n", app], check=True)
