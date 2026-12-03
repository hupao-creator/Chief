"""Measure first visible table rows and exercise the production execution viewport."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
sys.path.insert(0, str(ROOT))
from tools.benchmarks.gate.runner import lease
from tools.benchmarks.gate.ux import native_lease
from tools.verification.native_replay import NativeReplay

MODULES = ("ChiefPluginUI", "ChiefPluginAPI", "ChiefCore", "Markdown", "CAtomic", "cmark_gfm", "cmark_gfm_extensions")


def digest(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def source_identity(root):
    package = root / "app/macos"
    files = [package / "Package.resolved", package / "Package.swift"]
    for scope in ("Sources/Core", "Sources/Shared/PluginAPI", "Sources/Shared/PluginUI"):
        files.extend(sorted((package / scope).rglob("*.swift")))
    hashed = hashlib.sha256()
    for file in files:
        hashed.update(f"{file.relative_to(root)} {digest(file)}\n".encode())
    return hashed.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-tree", type=Path, default=ROOT)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--baseline", action="store_true", help="record pre-optimization observations without enforcing the new table view-count budget")
    args = parser.parse_args()
    root = args.source_tree.resolve()
    output = args.output.resolve()
    sources = [HERE / "Replay.swift", HERE / "Reader.swift"]
    with lease(), native_lease():
        output.mkdir(parents=True, exist_ok=False)
        revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
        collectors = [*sources, HERE / "run.py", ROOT / "tools/verification/native_replay.py",
                      root / "tools/verification/NativeReplayIsolation.swift"]
        report = {"revision": revision, "productionSourceSHA256": source_identity(root),
                  "collector": {p.name: digest(p) for p in collectors},
                  "hardware": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
                  "platform": platform.platform(), "swift": subprocess.check_output(["xcrun", "swift", "--version"], text=True).strip(),
                  "configuration": "SwiftPM Release, ChiefPluginUI", "baseline": args.baseline}
        replay = None
        try:
            subprocess.run(["xcrun", "swift", "build", "--package-path", "app/macos", "-c", "release",
                            "--disable-automatic-resolution", "--target", "ChiefPluginUI"], cwd=root, check=True)
            replay = NativeReplay(root, "MarkdownReadingReplay", "dev.chief.replay.markdown-reading", configuration="release",
                                  accessory=True, target_modules=MODULES)
            replay.compile(sources, ["-O"])
            report["executableSHA256"] = digest(replay.executable)
            result = replay.workspace / "observations.json"
            if replay.run([result], launch_services=False, timeout=120):
                raise RuntimeError((replay.root / "stdout.log").read_text()[-3000:])
            report.update(json.loads(result.read_text()))
            if source_identity(root) != report["productionSourceSHA256"]:
                raise RuntimeError("Production inputs changed during collection")
            report["tableBoundedAtEntry"] = all(s["textViews"] < 194 and not s["tailMountedAtEntry"]
                                                for s in report["samples"] if s["rows"] == 96)
            report["passed"] = all(report["checks"].values()) and (args.baseline or report["tableBoundedAtEntry"])
        finally:
            if replay:
                replay.close()
            (output / "report.json").write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
