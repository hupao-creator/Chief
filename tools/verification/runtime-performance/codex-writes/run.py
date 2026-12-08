"""Measure committed WAL bytes for native Codex progress on a disposable profile."""
from contextlib import closing
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import sqlite3
import struct
import subprocess
import sys
import tempfile

from peer import MODEL, OUTPUT, PAIRS, PREFIX

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
sys.path.insert(0, str(ROOT / "tools/verification/pbt/headless/fixture"))
from service import Service
sys.path.insert(0, str(ROOT / "tools/verification/local-http"))
from run import digest, wait_for

KEY = "thread:codex-writes"


def seed(root, binary):
    profile = root / "profile"
    subprocess.run([binary, profile], cwd=root, check=True)
    path = profile / "chief-go-state-v1/state.sqlite"
    with closing(sqlite3.connect(path)) as db, db:
        settings = json.loads(db.execute("SELECT body FROM records WHERE key='settings'").fetchone()[0])
        settings["moku"].update(hostHarnessPreference="codex", targetHarnessIds=["codex"])
        settings["pluginEnabled"].update({"harness:codex": True, "harness:claude": False})
        db.execute("UPDATE records SET body=? WHERE key='settings'", (json.dumps(settings).encode(),))
        record = {"id": "codex-writes", "harnessId": "codex", "revision": 1,
                  "sessionState": {"schema": "mokusei.harness.codex.thread.v1", "updatedAt": 1,
                                   "turns": [], "backgroundTerminals": []},
                  "observation": {"backgroundWork": None}, "cwd": str(root),
                  "settings": {"executablePath": str(root / "bin/codex"), "model": MODEL,
                               "thinking": {"mode": "effort", "effort": "medium"}, "serviceTier": "default",
                               "permissionMode": "ask-for-approval"}, "settingsRevision": 1,
                  "createdAt": 1, "updatedAt": 1, "title": "SQLite fixture", "tags": [], "tagEmojis": {}}
        db.execute("INSERT INTO records VALUES(?,?)", (KEY, json.dumps(record).encode()))
        db.execute("INSERT INTO entity_order VALUES('threads',0,?)", (record["id"],))
        db.execute("UPDATE store_meta SET revision=revision+1")
    return path


def record(db):
    raw = db.execute("SELECT body FROM records WHERE key=?", (KEY,)).fetchone()
    if raw:
        return json.loads(raw[0])
    return json.loads(b"".join(row[0] for row in db.execute(
        "SELECT body FROM record_chunks WHERE key=? ORDER BY part", (KEY,))))


def snapshot(db, path):
    with Path(str(path) + "-shm").open("rb") as f:
        index = f.read(96)
    with Path(str(path) + "-wal").open("rb") as f:
        wal = f.read(32)
    if len(index) != 96 or index[:48] != index[48:] or index[32:40] != wal[16:24]:
        raise ValueError("inconsistent WAL header")
    return {"threadRevision": record(db)["revision"], "walFrame": struct.unpack_from("=I", index, 16)[0],
            "walSalt": wal[16:24].hex(), "pageBytes": int.from_bytes(wal[8:12], "big")}


def observe(db):
    turn = record(db)["sessionState"]["turns"][-1]
    activities = [(a["id"], a["status"], a.get("detail")) for a in turn["activities"]]
    return turn["status"], turn.get("answer", ""), activities


def measure(binary, seed_binary):
    with tempfile.TemporaryDirectory(prefix="chief-codex-writes-") as temp:
        root = Path(temp).resolve()
        service = Service(binary, root, "")
        (root / "bin/codex").write_bytes(b"#!" + os.fsencode(sys.executable) + b"\n" + (HERE / "peer.py").read_bytes())
        path = seed(root, seed_binary)
        try:
            service.start()
            receipt = service.invoke("thread:follow-up", {"threadId": "codex-writes", "input": {
                "parts": [{"kind": "text", "text": "Collect fixture output"}]}})
            with closing(sqlite3.connect(path)) as db, closing(sqlite3.connect(path)) as pin:
                turn = record(db)["sessionState"]["turns"][-1]
                if turn["executionId"] != receipt["executionId"] or turn["status"] != "running":
                    raise ValueError("missing admitted running execution")
                pin.execute("BEGIN")
                pin.execute("SELECT revision FROM store_meta").fetchone()
                (root / "admitted").touch()
                wait_for(lambda: observe(db)[:2] == ("running", PREFIX))
                if [(ident, status) for ident, status, _ in observe(db)[2]] != [("tool", "running"), ("command", "running")]:
                    raise ValueError("missing running MCP tool or command")
                before = snapshot(db, path)
                (root / "burst").touch()
                command = ("command", "completed", OUTPUT.replace("\x00", "␀"))
                wait_for(lambda: command in observe(db)[2])
                after = snapshot(db, path)
                if (before["walSalt"] != after["walSalt"] or before["pageBytes"] != after["pageBytes"]
                        or after["walFrame"] <= before["walFrame"]):
                    raise ValueError("WAL recycled")
                (root / "finish").touch()
                expected = ("completed", PREFIX + "done", [("tool", "completed", None), command])
                wait_for(lambda: observe(db) == expected)
        finally:
            service.stop()
        with closing(sqlite3.connect(path)) as db:
            if observe(db) != expected:
                raise ValueError("terminal answer or activities changed on database reopen")
        frames = after["walFrame"] - before["walFrame"]
        return {"before": before, "after": after, "threadCommits": after["threadRevision"] - before["threadRevision"],
                "walFrames": frames, "walBytes": frames * (after["pageBytes"] + 24)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("seed", type=Path)
    parser.add_argument("--samples", type=int, choices=range(1, 11), default=3)
    parser.add_argument("--baseline-results", type=Path, help="require one changed Thread revision and lower WAL bytes per pair")
    args = parser.parse_args()
    binary, seed_binary = args.binary.resolve(), args.seed.resolve()
    result = {"binarySHA256": digest(binary), "seedSHA256": digest(seed_binary),
              "collectorSHA256": digest(Path(__file__)), "peerSHA256": digest(HERE / "peer.py"),
              "serviceSHA256": digest(ROOT / "tools/verification/pbt/headless/fixture/service.py"),
              "httpHelpersSHA256": digest(ROOT / "tools/verification/local-http/run.py"),
              "platform": platform.platform(), "sqlite": sqlite3.sqlite_version,
              "progressPairs": PAIRS, "changedBoundaries": 1,
              "answerSHA256": hashlib.sha256((PREFIX + "done").encode()).hexdigest(),
              "samples": [measure(binary, seed_binary) for _ in range(args.samples)]}
    if args.baseline_results:
        base = json.loads(args.baseline_results.read_text())
        for key, value in result.items():
            if key not in ("binarySHA256", "samples") and base[key] != value:
                raise ValueError(f"paired measurement identity differs: {key}")
        for a, b in zip(base["samples"], result["samples"], strict=True):
            if a["threadCommits"] <= 1 or b["threadCommits"] != 1:
                raise ValueError("baseline must reproduce excess commits and candidate must commit only completion")
            if a["before"]["pageBytes"] != b["before"]["pageBytes"] or b["walBytes"] >= a["walBytes"]:
                raise ValueError("expected lower write traffic with identical page size")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
