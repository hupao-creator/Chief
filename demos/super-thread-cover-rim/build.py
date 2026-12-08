"""Build the standalone covered Super Thread comparison from this checkout."""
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
parser.add_argument("--open", action="store_true")
parser.add_argument("--skip-build", action="store_true", help="Use current-worktree Debug native objects")
options = parser.parse_args()
targets = ("ChiefApplications", "ChiefHarnessClaude", "ChiefHarnessCodex")
modules = (*targets, "ChiefPluginUI", "ChiefPluginAPI", "ChiefCore",
           "Markdown", "CAtomic", "cmark_gfm", "cmark_gfm_extensions")
fixtures = source.parent / "super-thread-carousel"
with lease(), native_lease():
    if not options.skip_build:
        for target in targets:
            subprocess.run(["xcrun", "swift", "build", "--build-system", "native", "--package-path",
                            repo / "app/macos", "--target", target, "-j", "6"], check=True)
    replay = NativeReplay(repo, "SuperThreadCoverRim", "dev.chief.demo.super-thread-cover-rim", target_modules=modules)
    try:
        replay.compile([fixtures / "ReportSample.swift", fixtures / "ReportFixture.swift", source / "main.swift"],
                       extra_args=["-Xlinker", "-dead_strip"])
        app = repo / ".build/super-thread-cover-rim" / replay.application.name
        app.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["ditto", replay.application, app], check=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    finally:
        replay.temporary.cleanup()
print(app, flush=True)
if options.open:
    subprocess.run(["open", "-n", app], check=True)
