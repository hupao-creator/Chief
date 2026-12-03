"""Record two native Dock implementations at normal speed, during reversals and main-thread holds."""
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT))
from tools.verification.native_replay import NativeReplay

BASE = "909a57d84e23e231eaed583ca4ef89da873cdd67"
CHARACTER_BASE = "e94904475e145ff6f11f4ebc93664cff40b7aa0c"


def reference(replay):
    paths = []
    shell = ["NativeMokuDock", "NativeMokuDockIdentity"]
    character = ["NativeMokuCharacterMotion", "NativeMokuCapsuleBlink", "NativeMokuOrbitBlinks", "NativeMokuOrbitLayers",
                 "NativeMokuRunningGeometry", "NativeMokuReasoningArc", "NativeMokuReasoningPlacement",
                 "MokuReasoningContent", "MokuReasoningText"]
    for name in shell + character:
        revision = BASE if name in shell else CHARACTER_BASE
        directory = "MokuScene" if name.startswith("Native") else "Moku"
        path = f"app/macos/Sources/Host/{directory}/{name}.swift"
        source = subprocess.check_output(["git", "show", f"{revision}:{path}"], cwd=ROOT, text=True)
        # The pinned Dock owned its own character. These fixture-only scenes do
        # not supply reasoning text or use the host's diagnostic pointer.
        for original, replacement in [
            ("if let presentation { return presentation.reasoning }", ""),
            ("threadID?.string ?? presentation?.executionKey", "threadID?.string"),
            ("state.dockViewport(in: geometry.size)", "CGRect(origin: .zero, size: geometry.size)"),
            ("state.dockCharacter = character", ""),
            ("if state.dockCharacter === character { state.dockCharacter = nil }", ""),
            ("else { _ = state.dismissInputForEscape() }", "else { state.setInputOpen(false) }"),
            ("onFocusRequestAcquired: state.composerDidAcquireFocus,", ""),
            ("onEscape: escapeInput, onSend: send", "onSend: send"),
            ("NativeMokuDockIdentity(", "BaselineIdentity("), ("struct NativeMokuDockIdentity<", "struct BaselineIdentity<"),
            ("public struct NativeMokuDock:", "struct BaselineDock:"), ("private struct NativeMokuIdentityFlip<", "struct BaselineFlip<"),
            ("NativeMokuIdentityFlip(progress:", "BaselineFlip(progress:"),
        ]:
            source = source.replace(original, replacement)
        if name == "NativeMokuDock":
            # The replay changes routes directly and never dispatches keyboard shortcuts.
            source += "\nprivate extension View { func nativeReadingEscape(perform: (() -> Void)?) -> Self { self } }\n"
        target = replay.root / (name + ".swift")
        target.write_text("@testable import ChiefUI\n" + source)
        paths.append(target)
    return paths


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    out = parser.parse_args().output.resolve()
    out.mkdir(parents=True, exist_ok=False)
    with runpy.run_path(str(HERE.parent / "remaining/run.py"))["exclusive"]():
        subprocess.run(["xcrun", "swift", "build", "--package-path", "app/macos", "--product", "Chief",
                        "--only-use-versions-from-resolved-file", "-Xswiftc", "-warnings-as-errors"], cwd=ROOT, check=True)
        replay = NativeReplay(ROOT, "ChiefBarMotionReplay", "dev.chief.replay.bar-motion")
        try:
            inputs = reference(replay) + [HERE / "Fixture.swift", HERE / "Replay.swift", HERE.parent / "CollapseCapture.swift"]
            replay.compile(inputs, ["-package-name", "macos"])
            (out / "source.json").write_text(json.dumps({
                "base": BASE, "characterBase": CHARACTER_BASE, "head": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
                "dirty": bool(subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT)),
                "collector": {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs},
                "executable": hashlib.sha256(replay.executable.read_bytes()).hexdigest()
            }, indent=2))
            status = replay.run([], timeout=75, launch_services=False)
            replay.export(out)
            if (replay.root / "samples").exists():
                shutil.copytree(replay.root / "samples", out, dirs_exist_ok=True)
            if status:
                raise RuntimeError(f"Native comparison exited {status}, see {out}")
        finally:
            replay.close()


if __name__ == "__main__":
    main()
