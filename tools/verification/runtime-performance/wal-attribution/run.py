"""Compare development Store WAL diagnostics with SQLite's committed frame index."""
import argparse
from contextlib import closing
from datetime import datetime, timedelta
import importlib.util
import json
import os
import platform
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time
import uuid

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
CODEX = HERE.parent / "codex-writes"
sys.path[:0] = [str(ROOT), str(CODEX)]
from tools.benchmarks.gate.runner import lease

# Reuse the authenticated daemon, deterministic native peer and canonical seed
# from the existing Codex writer benchmark.
spec = importlib.util.spec_from_file_location("codex_writes", CODEX / "run.py")
codex = importlib.util.module_from_spec(spec)
spec.loader.exec_module(codex)
from service import Rejected

SUBSYSTEM = "com.mokusei.native.dev.diagnostics"
COLLECTOR = ROOT / "tools/diagnostics/incidents.py"
GIT_KEY = "application-collection:git.worktrees"


def frames(db, path):
    size = path.with_name(path.name + "-wal")
    if not size.exists() or size.stat().st_size == 0:
        return 0
    return codex.snapshot(db, path)["walFrame"]


def collection_revision(db):
    row = db.execute("SELECT body FROM records WHERE key=?", (GIT_KEY,)).fetchone()
    return int(row[0]) if row else 0


def logs(directory, pid, started):
    selection = (f'processID == {pid} AND subsystem == "{SUBSYSTEM}" AND category == "wal"')
    result = subprocess.check_output(["/usr/bin/log", "show", "--info", "--style", "ndjson", "--start",
                                      started.strftime("%Y-%m-%d %H:%M:%S"), "--predicate", selection], text=True)
    (directory / f"wal-{pid}.ndjson").write_text(result)
    return [e for line in result.splitlines() if line.strip()
            and (e := json.loads(line)).get("category") == "wal"]


def collected(directory, pid):
    capture = directory / f"wal-{pid}.ndjson"
    report = subprocess.check_output([sys.executable, COLLECTOR, "--input", capture, "--pid", str(pid)], text=True)
    (directory / f"incident-{pid}.json").write_text(report)
    return json.loads(report)["wal"]


def workload(service, db, checkout, visit, marker):
    if visit == 1:
        for barrier in ("admitted", "burst", "finish"):
            (service.root / barrier).touch()
        service.invoke("thread:follow-up", {"threadId": "codex-writes",
                       "input": {"parts": [{"kind": "text", "text": marker}]}})
        codex.wait_for(lambda: codex.observe(db)[:2] == ("completed", codex.PREFIX + "done"))
    current = collection_revision(db)
    (checkout / f"private-worktree-file-{visit}").write_text(marker)
    codex.wait_for(lambda: collection_revision(db) > current)
    state = service.state()
    settings = state["settings"]
    settings["moku"]["routingGuidance"] = marker
    if visit == 2:
        # An independent writer holds the RESERVED lock. The rejected change
        # must be counted as unknown, and the next write must remain measurable.
        db.execute("BEGIN IMMEDIATE")
        try:
            try:
                service.invoke("app:update-settings", {"expectedSettingsRevision": state["settingsRevision"], "settings": settings})
            except Rejected as error:
                if "locked" not in str(error).lower() and "busy" not in str(error).lower():
                    raise
            else:
                raise ValueError("competing SQLite writer did not reject the change")
        finally:
            db.rollback()
        if service.state()["settingsRevision"] != state["settingsRevision"]:
            raise ValueError("rejected change advanced the revision")
    result = service.invoke("app:update-settings", {"expectedSettingsRevision": state["settingsRevision"], "settings": settings})
    if result["status"] != "saved" or result["settingsRevision"] != state["settingsRevision"] + 1:
        raise ValueError("the settings change did not commit")


def run(binary, seed_binary, directory, *, enabled):
    directory.mkdir()
    with tempfile.TemporaryDirectory(prefix="chief-private-wal-") as tmp:
        root = Path(tmp).resolve()
        service = codex.Service(binary, root, "")
        (root / "bin/codex").write_bytes(b"#!" + os.fsencode(sys.executable) + b"\n" + (CODEX / "peer.py").read_bytes())
        checkout = root / "checkout"
        subprocess.run(["git", "init", "-q", "-b", "main", checkout], check=True)
        subprocess.run(["git", "-C", checkout, "-c", "user.name=Fixture", "-c", "user.email=fixture@invalid",
                        "commit", "-q", "--allow-empty", "-m", "Initial fixture"], check=True)
        path = codex.seed(root, seed_binary)
        with closing(sqlite3.connect(path)) as db, db:
            thread = codex.record(db)
            thread["cwd"] = str(checkout)
            db.execute("UPDATE records SET body=? WHERE key=?", (json.dumps(thread).encode(), codex.KEY))
        observations = []
        stores = set()
        for visit in (1, 2):
            started = datetime.now() - timedelta(seconds=1)
            marker = "private-wal-fixture-" + uuid.uuid4().hex
            with closing(sqlite3.connect(path)) as db, closing(sqlite3.connect(path)) as pin:
                checkpoint = db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
                if tuple(checkpoint) != (0, 0, 0):
                    raise ValueError(f"fixture WAL could not be truncated: {checkpoint}")
                pin.execute("BEGIN")
                pin.execute("SELECT revision FROM store_meta").fetchone()
                before = frames(db, path)
                service.start()
                pid = service.process.pid
                try:
                    if visit == 2:
                        if codex.observe(db)[:2] != ("completed", codex.PREFIX + "done"):
                            raise ValueError("the completed answer did not survive checkpoint and reopen")
                        if service.state()["settings"]["moku"]["routingGuidance"] != previous_marker:
                            raise ValueError("the setting did not survive checkpoint and reopen")
                    workload(service, db, checkout, visit, marker)
                    if enabled and visit == 1:
                        # Leave the Runtime alive with its existing Store. The
                        # fixed maximum wait is independent of clean-close output.
                        time.sleep(max(0, 62 - (datetime.now() - started).total_seconds()))
                        for attempt in range(8):
                            if any(" reason=interval " in e["eventMessage"] for e in logs(directory, pid, started)):
                                break
                            time.sleep(1)
                        else:
                            raise TimeoutError("no passive interval emitted by the running Store")
                finally:
                    service.stop()
                written = frames(db, path) - before
                if written <= 0:
                    raise ValueError("the external WAL reader observed no committed frames")
                pin.rollback()
                passive = db.execute("PRAGMA wal_checkpoint(PASSIVE)").fetchone()
                truncated = db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
                if passive != (0, written, written) or truncated != (0, 0, 0) or frames(db, path):
                    raise ValueError(f"SQLite did not checkpoint all {written} frames: {passive}, {truncated}")
            events = logs(directory, pid, started)
            report = collected(directory, pid)
            store = [e["eventMessage"] for e in events]
            observation = {"visit": visit, "pid": pid, "frames": written, "walEvents": len(store),
                           "passiveCheckpoint": passive, "truncateCheckpoint": truncated}
            if enabled:
                totals = report["sourcesByMeasuredPagePayload"]
                pages = sum(row["pages"] for row in totals)
                counts = {row["source"] for row in totals if row["pages"]}
                failures = sum(row["failed"] for row in totals)
                unknown = sum(row["unknown"] for row in totals)
                if pages != written or failures != int(visit == 2) or unknown != failures:
                    raise ValueError(f"PID {pid}: {pages} attributed pages, {written} WAL frames, "
                                     f"{failures} failed and {unknown} unknown")
                if len(report["openMarkers"]) != 1 or not totals:
                    raise ValueError("a live writer did not emit one open marker and measured totals")
                opening = report["openMarkers"][0]
                identity = opening["store"]
                if identity in stores or opening["counter"] != "available":
                    raise ValueError("the reopened Store did not have its own usable counter")
                stores.add(identity)
                observation.update(store=identity, runtimeRevision=opening["revision"], runtimeDirty=opening["dirty"])
                windows = report["windows"]
                if any(w["store"] != identity or w["pageBytes"] != opening["pageBytes"] for w in windows):
                    raise ValueError("a measurement belongs to a different Store or page size")
                closes = [(row["store"], row["lastWindow"], row["status"]) for row in report["closeMarkers"]]
                if closes != [(identity, windows[-1]["window"], "completed")]:
                    raise ValueError("clean shutdown did not confirm the last measured window")
                if report["edgeGaps"] or report["missingWindowsBetweenSamples"] or any(w["missingSourceRows"] for w in windows):
                    raise ValueError("incomplete WAL capture")
                if "application.git.sync" not in counts or (visit == 1 and "harness.codex.session" not in counts):
                    raise ValueError(f"public sources missing from interval: {sorted(counts)}")
                if any(private in line for line in store for private in (marker, str(checkout), service.connection["token"], "private-worktree-file")):
                    raise ValueError("a private fixture value reached the storage diagnostic")
            elif events or report["openMarkers"] or report["windows"]:
                raise ValueError("diagnostics escaped the permitted development configuration")
            observations.append(observation)
            previous_marker = marker
    return {"binarySHA256": codex.digest(binary), "enabled": enabled, "observations": observations}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", type=Path, required=True, help="development runtime with storage diagnostics")
    parser.add_argument("--quiet-runtime", type=Path, required=True, help="standalone unmarked or production runtime")
    parser.add_argument("--seed", type=Path, required=True, help="tools/verification/local-http/seed executable")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    with lease():
        args.output.mkdir(parents=True, exist_ok=False)
        checkout = subprocess.check_output(["git", "-C", ROOT, "rev-parse", "HEAD"], text=True).strip()
        dirty = bool(subprocess.check_output(["git", "-C", ROOT, "status", "--porcelain"]))
        results = {kind: run(binary.resolve(), args.seed.resolve(), args.output / kind, enabled=kind == "development")
                   for kind, binary in (("development", args.runtime), ("quiet", args.quiet_runtime))}
    results.update(seedSHA256=codex.digest(args.seed), verifierSHA256=codex.digest(Path(__file__)),
                   collectorSHA256=codex.digest(COLLECTOR), peerSHA256=codex.digest(CODEX / "peer.py"),
                   serviceSHA256=codex.digest(ROOT / "tools/verification/pbt/headless/fixture/service.py"),
                   verifierCheckout=checkout, verifierCheckoutDirty=dirty,
                   platform=platform.platform(), sqlite=sqlite3.sqlite_version)
    (args.output / "result.json").write_text(json.dumps(results, indent=2) + "\n")
    print(json.dumps(results))


if __name__ == "__main__":
    main()
