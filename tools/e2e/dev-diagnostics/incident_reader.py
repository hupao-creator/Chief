"""Check the incident reader against a synthetic Apple disk report and saved unified log."""
import argparse
from datetime import datetime, timedelta, timezone
import hashlib
import json
from pathlib import Path
import platform
import subprocess
import sys

READER = Path(__file__).resolve().parents[2] / "diagnostics/incidents.py"
PID = 1234
IMAGE = "01ABCDEF-0000-4000-9000-000000000001"
OTHER_IMAGE = "02ABCDEF-0000-4000-9000-000000000002"
BOOT = "00000000-0000-4000-9000-000000000001"
NEXT_BOOT = "00000000-0000-4000-9000-000000000002"
START = datetime(2026, 1, 8, 10, 0, 0, 125000, tzinfo=timezone(timedelta(hours=8)))
START_MS = int(START.timestamp()) * 1000 + 125


def event(second, message, pid=PID, image=IMAGE, boot=BOOT):
    return {"timestamp": (START + timedelta(seconds=second)).strftime("%Y-%m-%d %H:%M:%S.%f%z"),
            "eventType": "logEvent", "bootUUID": boot, "processID": pid, "processImageUUID": image,
            "subsystem": "com.mokusei.native.dev.diagnostics", "category": "wal", "eventMessage": message}


def window(store, seq, first, last, source, pages, sources=1):
    return (f"store.wal store={store} window={seq} start_ms={START_MS + first * 1000} "
            f"end_ms={START_MS + last * 1000} reason=interval sources={sources} source={source} "
            f"site=fixture.write:12 commits=1 failed=0 pages={pages} page_bytes=4096 unknown=0")


def run(output):
    report = output / "chief-runtime.diag"
    report.write_text(f"""Date/Time:        2026-01-08 10:00:00.125 +0800
End time:         2026-01-08 10:02:00.125 +0800
Command:          chief-runtime
PID:              {PID}
Event:            disk writes
Writes caused:    1.25 GB

Powerstats for:   chief-runtime [{PID + 1}] [unique pid 32134]
UUID:             {OTHER_IMAGE}

Powerstats for:   chief-runtime [{PID}] [unique pid 32135]
UUID:             {IMAGE.lower()}
""")
    # This store lost its first, third and fifth windows and one source from its second.
    selected = [
        event(0, "store.wal_open store=17 page_bytes=4096 counter=available revision=unknown dirty=unknown"),
        event(30, window(17, 2, 10, 30, "known", 5, sources=2)),
        event(70, window(17, 4, 50, 70, "no-pages", 0)),
        event(110, "store.wal_close store=17 last_window=5 status=completed"),
        # Emission after suspension. The logical window straddles the end of the incident.
        event(700, window(42, 1, 115, 130, "delayed", 3)),
    ]
    next_boot = event(86500, window(17, 2, 86470, 86500, "other-boot", 11), boot=NEXT_BOOT)
    distractors = [event(30, window(17, 2, 10, 30, "wrong-pid", 50), pid=PID + 1),
                   event(30, window(17, 2, 10, 30, "wrong-image", 80), image=OTHER_IMAGE),
                   event(700, window(42, 2, 140, 160, "outside", 20)), next_boot]
    commands = []

    def collect(name, events, *args):
        capture = output / (name + ".ndjson")
        capture.write_text("".join(json.dumps(row) + "\n" for row in events))
        command = [sys.executable, str(READER), "--input", str(capture), *args]
        commands.append(command)
        raw = subprocess.check_output(command, text=True, timeout=20)
        (output / (name + ".json")).write_text(raw)
        return json.loads(raw)

    result = collect("disk-window", selected + distractors, "--disk-report", str(report))
    expected_identity = {"pid": PID, "imageUUID": IMAGE, "start": "2026-01-08T02:00:00.125000+00:00",
                         "end": "2026-01-08T02:02:00.125000+00:00", "reportedDirtyVolume": "1.25 GB"}
    if result["diskReport"] != expected_identity:
        raise ValueError("The disk report did not select the target process image and UTC interval")
    wal = result["wal"]
    windows = {(w["store"], w["window"]): (w["missingSourceRows"], w["straddlesRequestedBoundary"])
               for w in wal["windows"]}
    if windows != {(17, 2): (1, False), (17, 4): (0, False), (42, 1): (0, True)}:
        raise ValueError(f"Incorrect selected windows, missing source counts or boundaries: {windows}")
    measured = {r["source"]: (r["commits"], r["pages"], r["pagePayloadBytes"]) for r in wal["sourcesByMeasuredPagePayload"]}
    if measured != {"known": (1, 5, 20480), "no-pages": (1, 0, 0), "delayed": (1, 3, 12288)}:
        raise ValueError(f"Incorrect measured sources: {measured}")
    for name, expected in [("edgeGaps", [(1, 1), (5, 5)]), ("missingWindowsBetweenSamples", [(3, 3)])]:
        if sorted((g["store"], g["firstMissing"], g["lastMissing"]) for g in wal[name]) != [(17, a, b) for a, b in expected]:
            raise ValueError(f"Incorrect {name}: {wal[name]}")

    empty = collect("no-measurements", distractors, "--disk-report", str(report))["wal"]
    if any(empty[k] for k in ("openMarkers", "closeMarkers", "windows", "sourcesByMeasuredPagePayload")):
        raise ValueError("Absent measurements were reported as observed counters")
    idle = collect("clean-idle", [selected[0], event(110, "store.wal_close store=17 last_window=0 status=completed")],
                   "--disk-report", str(report))["wal"]
    if (len(idle["closeMarkers"]) != 1 or idle["closeMarkers"][0]["lastWindow"] != 0
            or idle["edgeGaps"] or idle["sourcesByMeasuredPagePayload"]):
        raise ValueError("A witnessed idle close did not retain its zero-window receipt")
    both = collect("pid-reused", [selected[1], next_boot], "--pid", str(PID))["wal"]
    if sorted((w["bootUUID"], w["rows"][0]["pages"]) for w in both["windows"]) != [(BOOT, 5), (NEXT_BOOT, 11)]:
        raise ValueError("The same PID, executable, store and sequence were merged across boots")
    return {"commands": commands, "python": platform.python_version(),
            "commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=READER.parent, text=True).strip(),
            "replaySHA256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
            "readerSHA256": hashlib.sha256(READER.read_bytes()).hexdigest(), "status": "passed"}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    output = parser.parse_args().output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    (output / "summary.json").write_text(json.dumps(run(output), indent=2) + "\n")
