"""Build the native Agent card material inspector from this checkout."""
import argparse
from pathlib import Path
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
options = parser.parse_args()
modules = ("ChiefHarnessCodex", "ChiefPluginUI", "ChiefPluginAPI", "ChiefCore",
           "Markdown", "CAtomic", "cmark_gfm", "cmark_gfm_extensions")
with lease(), native_lease():
    subprocess.run(["xcrun", "swift", "build", "--build-system", "native", "--package-path", str(repo / "app/macos"),
                    "--target", "ChiefHarnessCodex", "-j", "6"], check=True)
    replay = NativeReplay(repo, "AgentCardGlass", "dev.chief.demo.agent-card-glass", target_modules=modules)
    try:
        replay.compile([source.parent / "running-emoji-badge/DemoAgentCard.swift", *sorted(source.glob("*.swift"))], extra_args=["-Xlinker", "-dead_strip"])
        app = repo / ".build/agent-card-glass" / replay.application.name
        app.parent.mkdir(exist_ok=True, parents=True)
        subprocess.run(["ditto", replay.application, app], check=True)
    finally:
        replay.close()
print(app, flush=True)
if options.open:
    subprocess.run(["open", "-n", app], check=True)
