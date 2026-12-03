"""Check SwiftUI's layout warnings against the executable of the mounted rail replay."""

import json
import subprocess
import time


def check_rail_layout(replay, output):
    pid = json.loads((replay.root / "runtime-isolation.json").read_text())["pid"]
    predicate = (f"processID == {pid} AND "
                 f"processImagePath == {json.dumps(str(replay.executable))} AND "
                 '(subsystem == "dev.chief.rail-layout-replay" OR '
                 '(subsystem == "com.apple.SwiftUI" AND category == "Invalid Configuration"))')
    deadline = time.monotonic() + 10
    while True:
        log = subprocess.check_output(["/usr/bin/log", "show", "--last", "5m", "--style", "ndjson",
                                       "--predicate", predicate], text=True, timeout=20)
        markers, warnings = [], []
        for line in log.splitlines():
            event = json.loads(line)
            if event.get("subsystem") == "dev.chief.rail-layout-replay":
                markers.append(event["eventMessage"])
            elif markers == ["rail-layout begin"] and "laid out reentrantly" in event.get("eventMessage", ""):
                warnings.append(event)
        if markers == ["rail-layout begin", "rail-layout end"] or time.monotonic() >= deadline:
            break
        time.sleep(0.5)

    # The workspace also hosts the Chief Bar. Attribute a skipped pass to the
    # caller in this replay's own image before assigning it to the rail.
    frames = [[frame["imageOffset"] for frame in event.get("backtrace", {}).get("frames", [])
               if frame["imageUUID"] == event["processImageUUID"]] for event in warnings]
    offsets = sorted({value for stack in frames for value in stack})
    symbols = {}
    if offsets:
        names = subprocess.check_output(["/usr/bin/atos", "-o", replay.executable, "-offset",
                                         *map(hex, offsets)], text=True).splitlines()
        symbols = dict(zip(offsets, names, strict=True))
    rows = []
    for event, stack in zip(warnings, frames):
        names = [symbols[value] for value in stack]
        rows.append({"time": event["timestamp"], "callers": names,
                     "rail": any("OverviewRailSurface" in name for name in names)})
    passed = (markers == ["rail-layout begin", "rail-layout end"]
              and all(row["callers"] and not row["rail"] and not row["callers"][0].startswith("0x") for row in rows))
    (output / "rail-layout-log.json").write_text(json.dumps({
        "pid": pid, "predicate": predicate, "markers": markers, "skippedLayouts": rows,
        "status": "passed" if passed else "failed"
    }, indent=2) + "\n")
    return passed
