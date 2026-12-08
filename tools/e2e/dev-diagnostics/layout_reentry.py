"""Replay a real SwiftUI hosting reentry fault in an isolated, offscreen AppKit panel."""
import argparse
from datetime import datetime, timedelta
import json
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))
from tools.benchmarks.gate.runner import lease
from tools.benchmarks.gate.ux import native_lease
from tools.diagnostics.incidents import LAYOUT_FAULT
from tools.e2e.report import sha256

SUBSYSTEM = "com.mokusei.native.dev.diagnostics"
DEV_ID = "com.mokusei.native.dev"
FIXTURE_ID = "dev.chief.replay.layout"
NATIVE = ROOT / "app/macos/Sources/LayoutDiagnostics"


def compile_fixture(directory):
    include = directory / "include"
    include.mkdir()
    shutil.copy2(NATIVE / "include/ChiefLayoutDiagnostics.h", include)
    (include / "module.modulemap").write_text('module ChiefLayoutDiagnostics { header "ChiefLayoutDiagnostics.h" export * }\n')
    obj = directory / "layout.o"
    binary = directory / "ChiefLayoutReplay"
    subprocess.run(["xcrun", "clang", "-fobjc-arc", "-fmodules", "-O2", "-g", "-Wall", "-Wextra", "-Werror",
                    "-mmacosx-version-min=26.0", "-I", include, "-c", NATIVE / "ChiefLayoutDiagnostics.m",
                    "-o", obj], check=True, timeout=90)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-target", f"{platform.machine()}-apple-macosx26.0",
                    "-I", include, HERE / "LayoutReentry.swift", obj, "-o", binary], check=True, timeout=120)
    return binary


def bundle(directory, executable, identifier, channel):
    contents = directory / "ChiefLayoutReplay.app/Contents"
    (contents / "MacOS").mkdir(parents=True)
    (contents / "Resources").mkdir()
    binary = contents / "MacOS" / executable.name
    shutil.copy2(executable, binary)
    (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": identifier, "CFBundleExecutable": binary.name,
                                                       "CFBundlePackageType": "APPL", "LSUIElement": True}))
    (contents / "Resources/build-provenance.json").write_text(json.dumps({"channel": channel}))
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", contents.parent], check=True, timeout=15,
                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    return binary


def record_case(directory, output, executable, case, mode, identifier, channel):
    binary = bundle(directory / case, executable, identifier, channel)
    home = directory / case / "home"
    home.mkdir()
    start = int(time.time()) - 1
    env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home), "PATH": "/usr/bin:/bin"}
    with subprocess.Popen([binary, mode], cwd=home, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as process:
        try:
            stdout, stderr = process.communicate(timeout=15)
        except subprocess.TimeoutExpired:
            process.kill()
            raise
        if process.returncode:
            raise RuntimeError(f"{case} fixture exited {process.returncode}: {stderr[-1000:]}")
    observed = json.loads(stdout)
    if observed["window"] <= 0 or observed["hosts"] != (2 if mode.startswith("ambiguous") else 1) or observed["invoked"] != (mode != "quiet"):
        raise ValueError(f"{case} did not mount the requested control: {observed}")
    predicate = (f'processID == {process.pid} AND (subsystem == "{SUBSYSTEM}" OR '
                 f'subsystem == "{FIXTURE_ID}" OR eventType == "activityCreateEvent" OR (subsystem == "com.apple.SwiftUI" AND eventMessage == "{LAYOUT_FAULT}"))')
    deadline = time.monotonic() + 10
    while True:
        raw = subprocess.check_output(["/usr/bin/log", "show", "--style", "ndjson", "--info", "--debug", "--backtrace",
                                       "--start", f"@{start}", "--predicate", predicate], text=True, timeout=20)
        rows = [json.loads(line) for line in raw.splitlines() if line]
        if any(row.get("subsystem") == FIXTURE_ID and row.get("eventMessage") == "layout replay finished" for row in rows):
            break
        if time.monotonic() >= deadline:
            raise ValueError(f"{case} lost its unified log completion marker")
        time.sleep(.25)
    capture = output / f"{case}.ndjson"
    capture.write_text(raw)
    faults = [row for row in rows if row.get("subsystem") == "com.apple.SwiftUI" and row.get("eventMessage") == LAYOUT_FAULT]
    if any(r.get("messageType") != "Fault" or not r.get("senderImagePath", "").startswith("/System/Library/")
           or "SwiftUI" not in r["senderImagePath"] for r in faults):
        raise ValueError(f"{case} fault did not come from the system SwiftUI framework")
    if bool(faults) != (mode != "quiet"):
        raise ValueError(f"{case} observed {len(faults)} genuine SwiftUI faults")
    markers = [row for row in rows if row.get("subsystem") == SUBSYSTEM and row.get("category") == "layout"]
    gated = identifier == DEV_ID and channel == "development"
    if any(row.get("eventMessage") == "layout.constraints installed" for row in markers) != gated or (not gated and markers):
        raise ValueError(f"{case} had unexpected development diagnostics")
    return {**observed, "pid": process.pid, "capture": capture.name, "faults": len(faults), "markers": len(markers)}


def report(capture, pid):
    result = subprocess.check_output([sys.executable, ROOT / "tools/diagnostics/incidents.py",
                                      "--input", capture, "--pid", str(pid)], text=True, timeout=20)
    return json.loads(result)["layout"]


def verify_reports(output, cases):
    for case, observed in cases.items():
        layout = report(output / observed["capture"], observed["pid"])
        if len(layout) != observed["faults"]:
            raise ValueError(f"{case} report omitted or added platform faults")
        known = [fault for fault in layout if fault["attribution"] == "synchronousReceiver"]
        unknown = [fault for fault in layout if fault["attribution"] == "unattributed"]
        if case == "fitting":
            # A single fittingSize query can enter constraints and then trigger a
            # second, independent layout pass on the same host and main thread.
            if not known or not unknown or len(known) + len(unknown) != len(layout):
                raise ValueError("sizing control did not observe both inside- and outside-scope faults")
        elif case in ("single", "ambiguous", "ambiguous-second", "nested"):
            if len(known) != len(layout):
                raise ValueError(f"{case} lost the synchronous constraint receiver")
        elif len(unknown) != len(layout):
            raise ValueError(f"{case} unexpectedly attributed a fault")
        expected_receiver = "NSHostingView" if case in ("fitting", "nested") else "ChiefLayoutFixtureContainer"
        for fault in known:
            candidates = fault.get("candidatesAtReceipt", "").split(",")
            hosts = {entry for entry in candidates if entry.endswith(":NSHostingView")}
            if (fault.get("receiverClass") != expected_receiver or fault.get("ownerAtReceipt") != "ChiefLayoutFixtureContainer"
                    or fault.get("window") != observed["window"] or not fault.get("receiver")
                    or fault.get("truncated") or len(hosts) != observed["hosts"]):
                raise ValueError(f"{case} failed to identify the known receiver, window and hosting candidates: {fault}")
        observed["layout"] = layout

    return incomplete_archive_controls(output, cases)


def incomplete_archive_controls(output, cases):
    # This replay copies authentic records into deliberately altered archives.
    # Only the archive controls change identity, timestamps or parent edges.
    case = cases["nested"]
    rows = [json.loads(line) for line in (output / case["capture"]).open()]
    inner = {fault["scopeActivity"] for fault in case["layout"]}
    if len(inner) != 1:
        raise ValueError("nested fixture needs one distinct observed inner receiver")
    inner = inner.pop()
    receipts = [r for r in rows if r.get("eventMessage", "").startswith("layout.constraints scope ")]
    outer = {r["activityIdentifier"] for r in receipts if " class=ChiefLayoutFixtureDriver " in r["eventMessage"]
             and f" window={case['window']} " in r["eventMessage"]}
    if len(outer) != 1:
        raise ValueError("nested fixture did not retain its outer driver receipt")
    outer = outer.pop()
    inner_receipt = next(r for r in receipts if r.get("activityIdentifier") == inner)
    stripped = [r for r in rows if r is not inner_receipt]
    older = datetime.fromisoformat(inner_receipt["timestamp"]) - timedelta(minutes=3)
    expired = dict(inner_receipt, timestamp=older.isoformat(), machTimestamp=1)
    foreign = dict(inner_receipt, processID=cases["other-bundle"]["pid"])
    no_stack = [{k: v for k, v in r.items() if k != "backtrace"}
                if r.get("eventMessage") == LAYOUT_FAULT else r for r in rows]
    innermost_create = next(r for r in rows if r.get("eventType") == "activityCreateEvent"
                            and r["activityIdentifier"] == inner)
    # A damaged or older archive could retain a link to an outer receiver.
    # The inner Chief activity without its receipt must prevent that fallback.
    parent_link = [dict(r, parentActivityIdentifier=outer) if r is innermost_create else r for r in stripped]
    no_thread = [dict(r, threadID=0) if r.get("eventMessage") == LAYOUT_FAULT else r for r in rows]
    controls = {
        "withoutFaultStack": (no_stack, "activityOnly"),
        "faultWithoutThread": (no_thread, "unattributed"),
        "withoutInnerReceipt": (stripped, "unattributed"),
        "missingInnerReceiptWithConstructedOuterEdge": (parent_link, "unattributed"),
        "expiredInnerReceipt": (stripped + [expired], "unattributed"),
        "foreignProcessInnerReceipt": (stripped + [foreign], "unattributed"),
    }
    with tempfile.TemporaryDirectory() as temp:
        archive = Path(temp) / "incomplete.ndjson"
        for name, (altered, expected) in controls.items():
            archive.write_text("".join(json.dumps(r) + "\n" for r in altered))
            actual = [r["attribution"] for r in report(archive, case["pid"])]
            if actual != [expected] * case["faults"]:
                raise ValueError(f"{name} reported {actual}, expected {expected}")
    return {name: expected for name, (_, expected) in controls.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    changed = subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT, text=True)
    receipt = {"sourceDirty": bool(changed.strip()), "sourceCommit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
               "sha256": {p.name: sha256(p) for p in [Path(__file__), HERE / "LayoutReentry.swift", NATIVE / "ChiefLayoutDiagnostics.m",
                                                    NATIVE / "include/ChiefLayoutDiagnostics.h", ROOT / "tools/diagnostics/incidents.py"]},
               "macOS": platform.mac_ver()[0], "arch": platform.machine(), "cases": {}}
    with lease(), native_lease(), tempfile.TemporaryDirectory() as temp:
        directory = Path(temp)
        executable = compile_fixture(directory)
        receipt["executableSHA256"] = sha256(executable)
        for case, mode, identifier, channel in (("single", "single", DEV_ID, "development"),
                                                ("ambiguous", "ambiguous", DEV_ID, "development"),
                                                ("ambiguous-second", "ambiguous-second", DEV_ID, "development"),
                                                ("nested", "nested", DEV_ID, "development"),
                                                ("quiet", "quiet", DEV_ID, "development"),
                                                ("fitting", "fitting", DEV_ID, "development"),
                                                ("release", "single", DEV_ID, "alpha"),
                                                ("other-bundle", "single", FIXTURE_ID, "development")):
            receipt["cases"][case] = record_case(directory, args.output, executable, case, mode, identifier, channel)
    receipt["incompleteArchiveControl"] = verify_reports(args.output, receipt["cases"])
    (args.output / "summary.json").write_text(json.dumps(receipt, indent=2) + "\n")


if __name__ == "__main__":
    main()
