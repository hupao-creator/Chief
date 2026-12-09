"""Run the nonactivating Chief Bar replay against this checkout's native modules."""
import argparse
from contextlib import contextmanager, ExitStack
import hashlib
import json
from pathlib import Path
import platform
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT))
from tools.benchmarks.gate.runner import lease
from tools.benchmarks.gate.ux import native_lease
from tools.verification.native_replay import NativeReplay

BASE = "9b61af09226e12e0c414273cf077154815e01e0a"
SCENE = "app/macos/Sources/Host/MokuScene"


def git(*arguments):
    return subprocess.check_output(["git", *arguments], cwd=ROOT)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


@contextmanager
def exclusive():
    deadline = time.monotonic() + 600
    while True:
        with ExitStack() as locks:
            try:
                locks.enter_context(lease())
                locks.enter_context(native_lease())
            except (RuntimeError, FileExistsError, BlockingIOError) as error:
                if isinstance(error, RuntimeError) and not isinstance(error.__cause__, BlockingIOError):
                    raise
                if time.monotonic() >= deadline:
                    raise
            else:
                yield
                return
        time.sleep(2)


def reference(replay):
    # Compile the original controller and eyes independently. Seeking changes
    # only the replay clock; production geometry and rasterization stay intact.
    paths = []
    for name in ("MokuReasoningContent", "MokuReasoningText", "NativeMokuReasoningArc",
                 "NativeMokuCapsuleBlink", "NativeMokuRunningGeometry", "NativeMokuCharacterMotion"):
        directory = SCENE if name.startswith("Native") else "app/macos/Sources/Host/Moku"
        source = git("show", f"{BASE}:{directory}/{name}.swift").decode()
        for symbol in ("NativeMokuRunningGeometry", "NativeMokuBlinkingEyes", "NativeMokuCapsuleBlinkTiming", "NativeMokuBlinkLayers",
                       "NativeMokuCharacterInput", "NativeMokuCharacterPose", "NativeMokuCharacterMotion", "NativeMokuCharacterSeat",
                       "NativeMokuCharacterSurface", "NativeMokuCharacterCanvas"):
            source = source.replace(symbol, symbol.replace("NativeMoku", "Reference"))
        if name.endswith("Motion"):
            source += """
extension ReferenceCharacterMotion {
    func configure(_ input: NativeMokuCharacterInput) {
        configure(ReferenceCharacterInput(expression: input.expression, focus: input.focus, running: input.running,
            reasoning: nil, presentsReasoning: false, executionKey: nil, capsuleSize: input.capsuleSize,
            cornerRadius: input.cornerRadius, motion: input.motion, dark: input.dark, immediateOrbit: input.immediateOrbit))
    }

    func seek(milliseconds: Double) {
        clock = transitionAt + milliseconds
        pose = sample(at: clock)
        visibilityChanged()
        link?.isPaused = true
    }
}
"""
        path = replay.root / ("Reference" + name + ".swift")
        path.write_text("@testable import ChiefUI\n" + source)
        paths.append(path)
    return paths


def check_settings_height_log(output, started):
    pid = json.loads((output / "runtime-isolation.json").read_text())["pid"]
    marker = "dev.chief.settings-layout-replay"
    warning = "Bound preference NativeSettingsPreferredHeightKey tried to update multiple times per frame."
    predicate = (f'processID == {pid} AND (subsystem == "{marker}" OR '
                 f'(subsystem == "com.apple.SwiftUI" AND eventMessage == "{warning}"))')
    deadline = time.monotonic() + 10
    while True:
        logs = subprocess.check_output(["/usr/bin/log", "show", "--start", f"@{started}", "--style", "ndjson",
                                        "--predicate", predicate], text=True, timeout=20)
        events = [json.loads(line) for line in logs.splitlines()]
        markers = [e["eventMessage"] for e in events if e.get("subsystem") == marker]
        complete = markers == ["settings-reveal begin", "settings-reveal end"]
        if complete or time.monotonic() >= deadline:
            break
        time.sleep(.5)
    warnings = [e["timestamp"] for e in events if e.get("eventMessage") == warning]
    (output / "settings-height-log.json").write_text(json.dumps(
        {"pid": pid, "predicate": predicate, "markers": markers, "warnings": warnings}, indent=2) + "\n")
    return complete and not warnings


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("cases", nargs="+", choices=["eyes", "identity-hold", "settings-reveal", "settings-return", "notice-exit", "routes", "routes-reduced", "tool-feedback", "orbit-fade", "orbit-gaze", "routes-offscreen", "tag-unread", "tag-activity", "tag-activity-reduced", "overview-badge-entries"])
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    with exclusive():
        # NativeReplay links the SwiftPM native backend's Objects.LinkFileList.
        subprocess.run(["xcrun", "swift", "build", "--build-system", "native", "--package-path", "app/macos", "--product", "Chief",
                        "--only-use-versions-from-resolved-file"], cwd=ROOT, check=True)
        replay = NativeReplay(ROOT, "ChiefBarRemainingReplay", "dev.chief.replay.bar-remaining")
        try:
            sources = sorted(HERE.glob("*.swift")) + [HERE.parent / "ReplayButtons.swift", HERE.parent / "CollapseCapture.swift"] + reference(replay)
            replay.compile(sources)
            meta = {"revision": git("rev-parse", "HEAD").decode().strip(),
                    "baseline": git("rev-parse", BASE).decode().strip(), "os": platform.mac_ver()[0],
                    "osBuild": subprocess.check_output(["sw_vers", "-buildVersion"], text=True).strip(),
                    "architecture": platform.machine(), "sdk": subprocess.check_output(["xcrun", "--show-sdk-version"], text=True).strip(),
                    "sourceDiffSHA256": hashlib.sha256(git("diff", "HEAD", "--", "app/macos/Sources")).hexdigest(),
                    "executableSHA256": digest(replay.executable), "collector": {p.name: digest(p) for p in [*sources, Path(__file__)]}}
            (args.output / "source.json").write_text(json.dumps(meta, indent=2) + "\n")
            failed = []
            for case in args.cases:
                started = int(time.time())
                try:
                    status = replay.run(["--" + case], launch_services=False, timeout=130,
                                        offline=case in {"tag-activity", "tag-activity-reduced", "overview-badge-entries"})
                finally:
                    replay.export(args.output / case)
                if (replay.workspace / "evidence").is_dir():
                    (replay.workspace / "evidence").rename(replay.root / (case + "-artifacts"))
                if not status and case == "settings-reveal" and not check_settings_height_log(args.output / case, started):
                    failed.append("settings-reveal height log failed; see settings-height-log.json")
                if status:
                    failed.append(f"{case} exited {status}: " + (replay.root / "stdout.log").read_text()[-1000:])
            if failed:
                raise RuntimeError("\n".join(failed))
        finally:
            replay.close()


if __name__ == "__main__":
    main()
