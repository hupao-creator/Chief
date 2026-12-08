#!/usr/bin/env python3
"""Read retained Chief incident evidence from macOS unified logs or an NDJSON capture."""
import argparse
from collections import defaultdict
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import re
import subprocess
import sys

LAYOUT_FAULT = ("NSHostingView is being laid out reentrantly while rendering its SwiftUI content. "
                "This is not supported and the current layout pass will be skipped.")


def timestamp(value):
    # .diag uses a space before its UTC offset. Unified log timestamps do not.
    value = re.sub(r"\s*([+-]\d{2})(\d{2})$", r"\1:\2", value.strip())
    value = value.removesuffix("Z") + "+00:00" if value.endswith("Z") else value
    return datetime.fromisoformat(value).astimezone(timezone.utc)


def disk_incident(path):
    """Bind an Apple diskwrites report to the target image, PID and wall interval."""
    fields = {}
    image = None
    in_process = False
    with path.open(encoding="utf-8") as stream:
        for line in stream:
            if line.startswith("Powerstats for:"):
                in_process = bool(re.fullmatch(r"Powerstats for:\s+chief-runtime \[(\d+)\](?: \[unique pid \d+\])?\s*",
                                               line) and fields.get("PID") == re.search(r"\[(\d+)\]", line)[1])
                continue
            if in_process and line.startswith("UUID:"):
                image = line.partition(":")[2].strip().upper()
                break
            name, _, value = line.partition(":")
            if name in ("Date/Time", "End time", "Command", "PID", "Event", "Writes caused"):
                fields.setdefault(name, value.strip())
    if fields.get("Command") != "chief-runtime" or fields.get("Event") != "disk writes":
        raise ValueError("expected an Apple disk writes report for chief-runtime")
    if not image or not re.fullmatch(r"[0-9A-F]{8}-(?:[0-9A-F]{4}-){3}[0-9A-F]{12}", image):
        raise ValueError("missing target process image UUID")
    start, end = timestamp(fields["Date/Time"]), timestamp(fields["End time"])
    if end < start:
        raise ValueError("disk report ends before it starts")
    return {"pid": int(fields["PID"]), "imageUUID": image, "start": start.isoformat(),
            "end": end.isoformat(), "reportedDirtyVolume": fields.get("Writes caused")}


def records(lines):
    for line_number, line in enumerate(lines, 1):
        if not line.strip():
            continue
        try:
            item = json.loads(line)
        except json.JSONDecodeError as error:
            raise ValueError(f"invalid unified log NDJSON at line {line_number}") from error
        if isinstance(item, dict) and item.get("timestamp") and item.get("processID"):
            yield item


def process_key(event):
    return (event.get("bootUUID", ""), event["processID"], event.get("processImageUUID", "").upper())


def public_process(key):
    boot, pid, image = key
    return {"bootUUID": boot, "pid": pid, "imageUUID": image}


def fields_after(message, prefix):
    fields = {}
    for part in message.removeprefix(prefix).split():
        key, sep, value = part.partition("=")
        if not sep or key in fields:
            raise ValueError(f"invalid {prefix.strip()} record")
        fields[key] = value
    return fields


def natural(fields, name):
    value = fields[name]
    if not value.isascii() or not value.isdecimal():
        raise ValueError(f"invalid numeric field {name}")
    return int(value)


def label(fields, name):
    value = fields[name]
    if not re.fullmatch(r"[a-zA-Z0-9_.:-]{1,1024}", value):
        raise ValueError(f"invalid code label in field {name}")
    return value


def wal_report(events, start, end):
    windows = {}
    opened = {}
    closed = {}
    unavailable = []
    for event in events:
        if event.get("subsystem") != "com.mokusei.native.dev.diagnostics" or event.get("category") != "wal":
            continue
        message = event.get("eventMessage", "")
        proc = process_key(event)
        if message.startswith("store.wal_unavailable "):
            data = fields_after(message, "store.wal_unavailable ")
            when = timestamp(event["timestamp"])
            if (not start or when >= start) and (not end or when <= end):
                unavailable.append({**public_process(proc), "at": event["timestamp"], "reason": label(data, "reason")})
            continue
        if message.startswith("store.wal_close "):
            when = timestamp(event["timestamp"])
            if (start and when < start) or (end and when > end):
                continue
            data = fields_after(message, "store.wal_close ")
            store = natural(data, "store")
            closed[(*proc, store)] = {**public_process(proc), "store": store, "at": event["timestamp"],
                                      "lastWindow": natural(data, "last_window"), "status": label(data, "status")}
            continue
        if message.startswith("store.wal_open "):
            if end and timestamp(event["timestamp"]) > end:
                continue
            data = fields_after(message, "store.wal_open ")
            store = natural(data, "store")
            marker = {**public_process(proc), "store": store, "at": event["timestamp"],
                      "counter": label(data, "counter"), "pageBytes": natural(data, "page_bytes")}
            if "revision" in data:
                marker["revision"] = label(data, "revision")
                marker["dirty"] = label(data, "dirty")
            opened[(*proc, store)] = marker
            continue
        if not message.startswith("store.wal "):
            continue
        data = fields_after(message, "store.wal ")
        first, last = natural(data, "start_ms"), natural(data, "end_ms")
        if first > last:
            raise ValueError("WAL window ends before it starts")
        if start is not None and last < start.timestamp() * 1000 or end is not None and first > end.timestamp() * 1000:
            continue
        store, seq = natural(data, "store"), natural(data, "window")
        key = (*proc, store, seq)
        page_bytes = natural(data, "page_bytes")
        window = windows.setdefault(key, {**public_process(proc), "store": store, "window": seq, "startMs": first,
                                          "endMs": last, "reason": label(data, "reason"), "pageBytes": page_bytes,
                                          "rows": {}})
        if (window["startMs"], window["endMs"], window["pageBytes"]) != (first, last, page_bytes):
            raise ValueError("inconsistent WAL window metadata")
        expected = natural(data, "sources")
        if window.setdefault("expectedSources", expected) != expected:
            raise ValueError("inconsistent number of source rows in a WAL window")
        source = label(data, "source")
        row = {name: natural(data, name) for name in ("commits", "failed", "pages", "unknown")}
        site = label(data, "site")
        row_key = (source, site)
        if row_key in window["rows"] and row != window["rows"][row_key]:
            raise ValueError("conflicting source counters in a WAL window")
        window["rows"][row_key] = row

    totals = {}
    previous = {}
    missing = []
    ordered = sorted(windows.values(), key=lambda w: (w["bootUUID"], w["pid"], w["imageUUID"], w["store"], w["window"]))
    for w in ordered:
        key = (w["bootUUID"], w["pid"], w["imageUUID"], w["store"])
        if key in previous and w["window"] > previous[key] + 1:
            missing.append({**public_process(key[:3]), "store": key[-1], "firstMissing": previous[key] + 1,
                            "lastMissing": w["window"] - 1})
        previous[key] = w["window"]
        w["straddlesRequestedBoundary"] = bool(start and w["startMs"] < start.timestamp()*1000 or
                                               end and w["endMs"] > end.timestamp()*1000)
        if "expectedSources" in w:
            w["missingSourceRows"] = w["expectedSources"] - len(w["rows"])
            if w["missingSourceRows"] < 0:
                raise ValueError("more WAL sources than the window declares")
        for (source, site), counts in w["rows"].items():
            total = totals.setdefault(source, {"source": source, "pages": 0, "pagePayloadBytes": 0,
                                                "commits": 0, "failed": 0, "unknown": 0})
            for name, value in counts.items():
                total[name] += value
            total["pagePayloadBytes"] += counts["pages"] * w["pageBytes"]
        w["rows"] = [{"source": s, "site": site, **row} for (s, site), row in sorted(w["rows"].items())]
    # Show earlier open receipts only for stores with selected activity.
    participating = {k[:-1] for k in windows} | set(closed)
    opened = {key: m for key, m in opened.items()
              if key in participating or not start or timestamp(m["at"]) >= start}
    edge_gaps = []
    sequences = defaultdict(list)
    for key in windows:
        sequences[key[:-1]].append(key[-1])
    for key in opened.keys() | closed.keys():
        seqs = sequences[key]
        saw_open = key in opened and (not start or timestamp(opened[key]["at"]) >= start)
        last_declared = closed[key]["lastWindow"] if key in closed else None
        gaps = []
        if seqs:
            if saw_open and min(seqs) > 1:
                gaps.append((1, min(seqs) - 1))
            if last_declared is not None and last_declared > max(seqs):
                gaps.append((max(seqs) + 1, last_declared))
        elif saw_open and last_declared:
            gaps.append((1, last_declared))
        for lo, hi in gaps:
            edge_gaps.append({**public_process(key[:3]), "store": key[-1], "firstMissing": lo, "lastMissing": hi})
    return {"openMarkers": list(opened.values()), "closeMarkers": list(closed.values()), "edgeGaps": edge_gaps,
            "unavailable": unavailable, "windows": ordered,
            "missingWindowsBetweenSamples": missing,
            "sourcesByMeasuredPagePayload": sorted(totals.values(), key=lambda t: (-t["pagePayloadBytes"], t["source"])),
            "measurement": "Whole retained windows overlapping the selection. Page payload counts exclude frame headers, "
                           "checkpoint writes and filesystem accounting. An empty result means no retained matching measurements."}


def layout_predicate():
    system_fault = f'(subsystem == "com.apple.SwiftUI" AND eventMessage == "{LAYOUT_FAULT}")'
    return ('(subsystem == "com.mokusei.native.dev.diagnostics" AND category == "layout") OR '
            + system_fault)


def has_witness(witness, event):
    match = re.fullmatch(r"([a-fA-F0-9-]{36})/(\d+)-(\d+)", witness)
    if not match:
        return False
    low, high = int(match[2]), int(match[3])
    return any(isinstance(frame, dict) and str(frame.get("imageUUID", "")).upper() == match[1].upper()
               and isinstance(frame.get("imageOffset"), int) and low <= frame["imageOffset"] <= high
               for frame in (event.get("backtrace") or {}).get("frames", []))


def layout_report(events, start, end):
    scopes = {}
    parents = defaultdict(set)
    faults = []
    for event in events:
        message = event.get("eventMessage", "")
        if event.get("eventType") == "activityCreateEvent" and event.get("activityIdentifier"):
            # Receiver activities are reused. Never walk past a missing nested
            # receiver receipt to an older scope with the same binary witness.
            bridge = (event.get("eventMessage") == "Activity for state dumps" and event.get("threadID"))
            parents[(*process_key(event), event["activityIdentifier"])].add(
                (event.get("parentActivityIdentifier", 0), event.get("threadID")) if bridge else (0, None))
        elif event.get("subsystem") == "com.apple.SwiftUI" and message == LAYOUT_FAULT:
            at = timestamp(event["timestamp"])
            if (start is None or at >= start) and (end is None or at <= end):
                faults.append(event)
        elif (event.get("subsystem") == "com.mokusei.native.dev.diagnostics" and
              event.get("category") == "layout" and message.startswith("layout.constraints scope ")):
            key = (*process_key(event), event.get("activityIdentifier", 0))
            if key[-1] and key[0] and key[2]:
                scopes.setdefault(key, []).append(event)
    result = []
    for fault in faults:
        proc = process_key(fault)
        report = {**public_process(proc), "timestamp": fault["timestamp"], "thread": fault.get("threadID"),
                  "activity": fault.get("activityIdentifier"), "attribution": "unattributed"}
        result.append(report)
        aid = fault.get("activityIdentifier")
        chain = []
        while aid and aid not in chain and len(chain) < 24:
            chain.append(aid)
            # A recent but unrelated activity is never evidence of ownership.
            matches = [s for s in scopes.get((*proc, aid), [])
                       if fault.get("threadID") and s.get("threadID") == fault["threadID"] and
                       0 <= (timestamp(fault["timestamp"]) - timestamp(s["timestamp"])).total_seconds() <= 65]
            if not matches:
                links = parents.get((*proc, aid), ())
                parent, thread = next(iter(links)) if len(links) == 1 else (0, None)
                aid = parent if thread and thread == fault.get("threadID") else 0
                continue
            if len(matches) != 1:
                break
            scope = fields_after(matches[0]["eventMessage"], "layout.constraints scope ")
            witnessed = has_witness(scope.get("witness", ""), fault)
            report.update({"attribution": "synchronousReceiver" if witnessed else "activityOnly",
                           "scopeActivity": aid, "window": int(scope["window"]), "receiver": natural(scope, "receiver"),
                           "receiverClass": label(scope, "class"), "ownerAtReceipt": label(scope, "owner"),
                           "candidatesAtReceipt": scope["candidates"], "truncated": bool(natural(scope, "truncated")),
                           "recentInput": label(scope, "recentInput")})
            break
        report["activityChain"] = chain
    return result


def select_events(events, pid, image):
    for event in events:
        if pid is not None and event["processID"] != pid:
            continue
        if image and event.get("processImageUUID", "").upper() != image:
            continue
        keys = ["timestamp", "threadID", "processID", "bootUUID", "processImageUUID", "activityIdentifier",
                "parentActivityIdentifier", "eventType", "subsystem", "category"]
        if event.get("eventType") == "activityCreateEvent":
            keys.append("eventMessage")
        elif event.get("subsystem") == "com.apple.SwiftUI" and event.get("eventMessage") == LAYOUT_FAULT:
            keys.extend(("eventMessage", "backtrace", "processImagePath"))
        elif event.get("subsystem") == "com.mokusei.native.dev.diagnostics" and event.get("category") in ("wal", "layout"):
            keys.append("eventMessage")
        else:
            continue
        yield {k: event[k] for k in keys if k in event}


def read_log(args, start, end, pid, predicate):
    if pid is not None:
        predicate = f"processID == {pid} AND ({predicate})"
    command = ["/usr/bin/log", "show", "--style", "ndjson", "--info", "--debug", "--backtrace", "--predicate", predicate]
    if args.archive:
        command += ["--archive", str(args.archive)]
    if start:
        command += ["--start", "@" + str(int(start.timestamp()))]
    if end:
        command += ["--end", "@" + str(int(end.timestamp()) + 1)]
    with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as proc:
        try:
            yield from records(proc.stdout)
        except BaseException:
            proc.kill()
            raise
        if proc.wait() != 0:
            raise RuntimeError("macOS log show failed")


def activity_edges(args, events, start, end):
    # SwiftUI can nest the fault in a system activity for state dumps. Its
    # creation record, containing the true parent, can appear after the fault.
    # Fetch only the IDs needed to resolve actual warnings in each process.
    targets = defaultdict(set)
    scope_ids = defaultdict(set)
    for e in events:
        aid = e.get("activityIdentifier")
        if not aid:
            continue
        proc = process_key(e)
        if e.get("subsystem") == "com.apple.SwiftUI" and e.get("eventMessage") == LAYOUT_FAULT:
            when = timestamp(e["timestamp"])
            if (not start or when >= start) and (not end or when <= end):
                targets[proc].add(aid)
        elif e.get("category") == "layout" and e.get("eventMessage", "").startswith("layout.constraints scope "):
            scope_ids[proc].add(aid)
    for proc, pending in targets.items():
        # Without a receipt from this image and boot, no edge can attribute a fault.
        if proc not in scope_ids:
            continue
        seen = set(scope_ids[proc])
        for _ in range(24):
            batch = sorted(pending - seen)
            if not batch:
                break
            seen.update(batch)
            pending = set()
            for offset in range(0, len(batch), 64):
                ids = ",".join(str(n) for n in batch[offset:offset + 64])
                predicate = f'eventType == "activityCreateEvent" AND activityIdentifier IN {{{ids}}}'
                for edge in read_log(args, start - timedelta(minutes=5) if start else None,
                                     end + timedelta(minutes=2) if end else None, proc[1], predicate):
                    if (edge.get("eventType") == "activityCreateEvent" and process_key(edge) == proc
                            and edge.get("activityIdentifier") in batch):
                        yield edge
                        parent = edge.get("parentActivityIdentifier")
                        if parent and edge.get("eventMessage") == "Activity for state dumps":
                            pending.add(parent)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--input", type=Path, help="read saved log show --style ndjson output")
    source.add_argument("--archive", type=Path, help="read a macOS .logarchive")
    period = parser.add_mutually_exclusive_group()
    period.add_argument("--disk-report", type=Path, help="select the PID, image and time from a chief-runtime disk writes .diag")
    period.add_argument("--start", help="inclusive ISO date/time, local time if no offset")
    period.add_argument("--last", help="live time window measured from now, e.g. 30m or 12h")
    parser.add_argument("--end", help="inclusive ISO date/time paired with --start")
    parser.add_argument("--pid", type=int, help="select a specific process, including an isolated Dev fixture")
    args = parser.parse_args()
    if bool(args.start) != bool(args.end):
        parser.error("--start and --end must be supplied together")
    if args.pid is not None and args.pid < 1:
        parser.error("--pid must be positive")
    if args.disk_report and args.pid:
        parser.error("--disk-report selects its own PID and image")
    start = end = incident = image = None
    pid = args.pid
    if args.disk_report:
        incident = disk_incident(args.disk_report)
        pid, image = incident["pid"], incident["imageUUID"]
        start, end = timestamp(incident["start"]), timestamp(incident["end"])
    elif args.start:
        start, end = timestamp(args.start), timestamp(args.end)
        if start > end:
            parser.error("--start must precede --end")
    elif args.last or (not args.input and not args.archive):
        duration = re.fullmatch(r"(\d+)([smhd])", args.last or "1h")
        if not duration or int(duration[1]) < 1:
            parser.error("--last requires a positive duration such as 30m")
        end = datetime.now(timezone.utc)
        start = end - timedelta(seconds=int(duration[1]) * {"s": 1, "m": 60, "h": 3600, "d": 86400}[duration[2]])
    if args.input:
        with args.input.open(encoding="utf-8") as stream:
            events = list(select_events(records(stream), pid, image))
    else:
        # Include scope receipts preceding a fault and WAL totals emitted after
        # an incident. The report below still filters on the requested interval.
        first = start - timedelta(minutes=5) if start else None
        last = end + timedelta(minutes=2) if end else None
        # A suspended or busy Runtime may report a logical WAL window long
        # after the incident ends. Select using its counters' own start/end.
        storage = 'subsystem == "com.mokusei.native.dev.diagnostics" AND category == "wal"'
        wal_start = None if incident else first
        events = list(select_events(read_log(args, wal_start, None, pid, storage), pid, image))
        if not incident:
            events.extend(select_events(read_log(args, first, last, pid, layout_predicate()), pid, image))
    if pid is None:
        # An instrumented development bundle can be renamed. Retain its exact
        # faults by process identity; also recognize the historic canonical app.
        dev_processes = {process_key(e) for e in events if e.get("category") == "layout"
                         and e.get("subsystem") == "com.mokusei.native.dev.diagnostics"}
        events = [e for e in events if e.get("subsystem") != "com.apple.SwiftUI"
                  or process_key(e) in dev_processes
                  or e.get("processImagePath", "").endswith("/Chief Native Dev.app/Contents/MacOS/Chief")]
    if not args.input and not incident:
        events.extend(list(activity_edges(args, events, start, end)))
    wal = wal_report(events, start, end)
    if incident and len({w["bootUUID"] for w in wal["windows"]}) > 1:
        # The Apple report has a process image and PID, but no boot UUID.
        wal["sourcesByMeasuredPagePayload"] = []
        wal["rankingWithheld"] = "Multiple boots match this disk report. Inspect each boot's windows separately."
    out = {"start": start.isoformat() if start else None, "end": end.isoformat() if end else None,
           "diskReport": incident, "wal": wal, "layout": layout_report(events, start, end)}
    print(json.dumps(out, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, RuntimeError) as error:
        sys.exit(str(error))
