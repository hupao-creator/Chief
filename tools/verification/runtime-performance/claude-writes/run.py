"""Measure an isolated chief-runtime through its authenticated thread:follow-up command."""
import argparse
import contextlib
import hashlib
import json
import os
import platform
import sqlite3
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
sys.path.insert(0, str(ROOT / "tools/verification/local-http"))
from run import Client, digest, wait_for

KEY = "thread:claude-writes"
PREFIX = "prefix" * 32768


def read_record(db):
    inline = db.execute("SELECT body FROM records WHERE key=?", (KEY,)).fetchone()
    if inline:
        raw = inline[0]
    else:
        raw = b"".join(row[0] for row in db.execute(
            "SELECT body FROM record_chunks WHERE key=? ORDER BY part", (KEY,)))
    return json.loads(raw)


def seed(profile, root, seed_binary):
    subprocess.run([seed_binary, profile], cwd=root, check=True)
    path = profile / "chief-go-state-v1/state.sqlite"
    record = {"id": "claude-writes", "harnessId": "claude", "revision": 1,
              "sessionState": {"version": 2, "turns": [], "nativeNotifications": []},
              "observation": {"backgroundWork": None}, "cwd": str(root),
              "settings": {"executablePath": str(root / "claude"), "model": "fixture-model",
                           "permissionMode": "manual", "thinking": {"mode": "fixed"}}, "settingsRevision": 1,
              "createdAt": 1, "updatedAt": 1, "title": "SQLite write fixture", "tags": [], "tagEmojis": {}}
    with contextlib.closing(sqlite3.connect(path)) as db, db:
        db.execute("INSERT INTO records VALUES(?, ?)", (KEY, json.dumps(record).encode()))
        db.execute("INSERT INTO entity_order VALUES('threads',0,?)", (record["id"],))
        db.execute("UPDATE store_meta SET revision=revision+1")
    return path


def event_state(record):
    turn = record["sessionState"]["turns"][-1]
    return (turn["status"], [item["content"] for item in turn["timeline"] if item["kind"] == "assistant"],
            [(item["id"], item["status"]) for item in turn["activities"]])


def snapshot(path, db):
    # SQLite wal-index header mxFrame is native-endian. The pinned reader
    # prevents WAL recycling across the burst. Verify salts and both headers.
    header = Path(str(path) + "-shm").read_bytes()[:96]
    if header[:48] != header[48:96]:
        raise ValueError("WAL header changed during sample")
    wal = Path(str(path) + "-wal")
    with wal.open("rb") as f:
        prefix = f.read(32)
    page_size = struct.unpack(">I", prefix[8:12])[0]
    if page_size not in (4096, 8192) or header[32:40] != prefix[16:24]:
        raise ValueError("unexpected WAL format")
    return {"threadRevision": read_record(db)["revision"],
            "storeRevision": db.execute("SELECT revision FROM store_meta").fetchone()[0],
            "walFrame": struct.unpack_from("=I", header, 16)[0],
            "walSalt": prefix[16:24].hex(), "pageBytes": page_size}


def measure(binary, seed_binary):
    with tempfile.TemporaryDirectory(prefix="chief-claude-write-") as work:
        root = Path(work).resolve()
        profile = root / "profile"
        peer = root / "claude"
        peer.write_bytes(b"#!" + os.fsencode(sys.executable) + b"\n" + (HERE / "peer.py").read_bytes())
        peer.chmod(0o700)
        path = seed(profile, root, seed_binary)
        env = {"HOME": str(root), "TMPDIR": str(root), "PATH": str(root) + ":/usr/bin:/bin",
               "CHIEF_HEADLESS": "1", "SHELL": "/bin/sh", "CFFIXED_USER_HOME": str(root)}
        proc = subprocess.Popen([binary, "serve", "--data-dir", profile], env=env, cwd=root,
                                stdout=subprocess.DEVNULL)
        try:
            discovery = profile / "runtime/connection.json"
            wait_for(lambda: discovery.exists() or proc.poll() is not None)
            conn = json.loads(discovery.read_text())
            if conn["pid"] != proc.pid or Path(conn["dataDir"]).resolve() != profile:
                raise ValueError("wrong runtime")
            client = Client(conn, lambda **values: None)
            receipt = client.invoke("admit", "thread:follow-up", {"threadId": "claude-writes",
                                    "input": {"parts": [{"kind": "text", "text": "Run the SQLite fixture"}]}})
            with contextlib.closing(sqlite3.connect(path)) as db, contextlib.closing(sqlite3.connect(path)) as pin:
                record = read_record(db)
                turn = record["sessionState"]["turns"][-1]
                if turn["executionId"] != receipt["executionId"] or turn["status"] != "running":
                    raise ValueError("missing admitted running execution")
                if turn["prompts"] != ["Run the SQLite fixture"]:
                    raise ValueError("missing admitted input")
                pin.execute("BEGIN")
                pin.execute("SELECT revision FROM store_meta").fetchone()
                admitted = snapshot(path, db)
                (root / "begin").touch()
                wait_for(lambda: event_state(read_record(db)) == ("running", [PREFIX], []))
                before = snapshot(path, db)
                (root / "burst").touch()
                wait_for(lambda: event_state(read_record(db)) == ("running", [PREFIX], [("checkpoint", "running")]), timeout=45)
                after = snapshot(path, db)
                if before["walSalt"] != after["walSalt"] or before["walFrame"] >= after["walFrame"]:
                    raise ValueError("WAL recycled or failed to record the checkpoint activity")
                (root / "finish").touch()
                expected = ("completed", [PREFIX + "end"], [("checkpoint", "completed")])
                wait_for(lambda: event_state(read_record(db)) == expected)
                terminal = snapshot(path, db)
                if len({p["walSalt"] for p in (admitted, before, after, terminal)}) != 1:
                    raise ValueError("WAL recycled during workload")
        finally:
            if proc.poll() is None:
                proc.terminate()
                if proc.wait(timeout=30) != 0:
                    raise RuntimeError("runtime failed to terminate cleanly")
        with contextlib.closing(sqlite3.connect(path)) as db:
            if event_state(read_record(db)) != expected:
                raise ValueError("completed answer or hook state did not survive reopen")
        frames = after["walFrame"] - before["walFrame"]
        return {"admitted": admitted, "beforeBurst": before, "afterBurst": after, "terminal": terminal, "redundantFrames": 192, "changedFrames": 1,
                "burstThreadRevisions": after["threadRevision"] - before["threadRevision"],
                "burstStoreRevisions": after["storeRevision"] - before["storeRevision"],
                "burstWALFrames": frames, "burstWALBytes": frames * (24 + after["pageBytes"]),
                "answerSHA256": hashlib.sha256((PREFIX + "end").encode()).hexdigest(),
                "durableChecks": ["admission", "stream prefix", "running hook", "terminal answer and hook", "reopen"]}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("binary", type=Path)
    p.add_argument("seed", type=Path)
    p.add_argument("--samples", type=int, default=3)
    args = p.parse_args()
    binary, seed_binary = args.binary.resolve(), args.seed.resolve()
    print(json.dumps({"binarySHA256": digest(binary), "seedSHA256": digest(seed_binary),
                      "collectorSHA256": digest(Path(__file__)), "peerSHA256": digest(HERE / "peer.py"),
                      "platform": platform.platform(), "sqlite": sqlite3.sqlite_version,
                      "samples": [measure(binary, seed_binary) for _ in range(args.samples)]}, indent=2))


if __name__ == "__main__":
    main()
