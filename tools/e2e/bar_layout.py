"""Replay the Chief Bar's first layout in a signed development workspace."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from tools.benchmarks.gate.ux import native_lease
from tools.e2e.report import save, sha256


def running_copy(executable):
    # open -n -g leaves the user's current app active. The private bundle path
    # identifies our own process even if startup fails before the PID receipt.
    listing = subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True)
    for row in listing.splitlines():
        pid, _, path = row.strip().partition(" ")
        if path.strip().endswith("/Contents/MacOS/Chief") and Path(path.strip()).resolve() == executable:
            return int(pid)
    return None


def observe(executable, pid, uuid, started):
    predicate = (f'processID == {pid} AND (subsystem == "com.mokusei.native.dev.diagnostics" '
                 'OR (subsystem == "com.apple.SwiftUI" AND '
                 'eventMessage BEGINSWITH "NSHostingView is being laid out reentrantly"))')
    events = json.loads(subprocess.check_output(["/usr/bin/log", "show", "--style", "json",
                                                 "--start", started, "--predicate", predicate], text=True))
    milestones, warnings = [], []
    for e in events:
        # Unified logging can report another copy of the same Mach-O for this
        # UUID. The fresh PID receipt and ps already verified our executing path.
        if e.get("processImageUUID") != uuid:
            continue
        if e["subsystem"] != "com.apple.SwiftUI":
            milestones.append(e["eventMessage"].partition(" trace=")[0])
            continue
        offsets = [hex(f["imageOffset"]) for f in e["backtrace"]["frames"] if f["imageUUID"] == uuid]
        frames = subprocess.check_output(["atos", "-o", executable, "-offset", *offsets],
                                         text=True).splitlines() if offsets else []
        warnings.append(dict(time=e["timestamp"], message=e["eventMessage"], offsets=offsets, appFrames=frames))
    return dict(started=started, pid=pid, milestones=milestones, warnings=warnings)


def launch(bundle, directory, uuid):
    executable = bundle / "Contents/MacOS/Chief"
    profile = directory / "profile"
    profile.mkdir()
    save(profile / "desktop-preferences.json", {"onboardingCompleted": True})
    receipt = directory / "ready.json"
    started = time.strftime("%Y-%m-%d %H:%M:%S%z")
    try:
        subprocess.run(["/usr/bin/open", "-n", "-g", bundle, "--args", "--data-dir", profile,
                        "--launch-receipt", receipt], check=True)
        deadline = time.monotonic() + 30
        while not receipt.exists() and time.monotonic() < deadline:
            time.sleep(.1)
        pid = json.loads(receipt.read_text())["pid"]
        if running_copy(executable) != pid:
            raise RuntimeError("Launch receipt does not identify the isolated Chief process")
        # Keep the workspace alive through first hydration and layout.
        time.sleep(8)
        result = observe(executable, pid, uuid, started)
        if running_copy(executable) != pid:
            raise RuntimeError("Chief exited during the workspace visit")
        return result
    finally:
        if (pid := running_copy(executable)) is not None:
            os.kill(pid, signal.SIGTERM)
        subprocess.run([bundle / "Contents/MacOS/chief-runtime", "stop", "--data-dir", profile],
                       check=True, capture_output=True, timeout=60)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    source = args.app.resolve(strict=True)
    provenance = json.loads((source / "Contents/Resources/build-provenance.json").read_text())
    if provenance["channel"] != "development":
        parser.error("Use a development bundle with native operational diagnostics")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", source], check=True)
    args.output.mkdir(parents=True, exist_ok=False)
    performance_lock = Path(tempfile.gettempdir()) / f"mokusei-performance-{os.getuid()}.lock"
    with performance_lock.open("a") as host:
        fcntl.flock(host, fcntl.LOCK_EX)
        with native_lease(), tempfile.TemporaryDirectory(prefix="chief-bar-layout-") as tmp:
            return verify(source, Path(tmp).resolve(), args.output, provenance)


def verify(source, root, output, provenance):
    bundle = root / "Replay.app"
    shutil.copytree(source, bundle, symlinks=True)
    executable = bundle / "Contents/MacOS/Chief"
    uuid = subprocess.check_output(["dwarfdump", "--uuid", executable], text=True).split()[1]
    result = launch(bundle, root, uuid)
    expected = {"runtime.connection connected", "overview.layout geometry_admitted"}
    attributed = all(w["appFrames"] and all(" (in Chief)" in f for f in w["appFrames"])
                     for w in result["warnings"])
    bar_frames = [f for w in result["warnings"] for f in w["appFrames"] if "NativeMokuBarMaterial.place" in f]
    result.update(provenance=provenance, executableSHA256=sha256(executable), imageUUID=uuid,
                  osBuild=subprocess.check_output(["sw_vers", "-buildVersion"], text=True).strip(),
                  collectorSHA256=sha256(Path(__file__)), passed=expected.issubset(result["milestones"])
                  and attributed and not bar_frames)
    save(output / "layout.json", result)
    return 0 if result["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
