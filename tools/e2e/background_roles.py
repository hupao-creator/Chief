"""Replay legacy role settings against real Runtime and a local Codex model peer."""
import argparse
import copy
import json
from pathlib import Path
import sqlite3
import sys
import uuid

sys.path.append(str(Path(__file__).resolve().parents[1] / "benchmarks"))
from adapter import wait_for
from gate.runner import lease
from build import validate
from lifecycle import Session
from report import save, sha256


TAG, REPORT = "tag.settings", "report.settings"
MODES = {"codex": "approve-for-me", "claude": "auto", "opencode": "auto"}
CODEX_POLICY = {"permissionMode": "approve-for-me", "approvalPolicy": "on-request",
                "approvalsReviewer": "auto_review", "sandbox": "workspace-write"}


def roles(settings):
    return {entry["id"]: entry["value"] for entry in settings["pluginSettings"]}


def check_profiles(settings, chief):
    assert settings["moku"]["executionHarnesses"]["codex"] == chief
    assert settings["pluginEnabled"].get("extension:tag") is None
    assert "enabled" not in roles(settings)[TAG]
    for value in (roles(settings)[TAG], roles(settings)[REPORT]):
        profile = value if value["mode"] == "override" else value["independent"]
        for harness, mode in MODES.items():
            assert profile["harnesses"][harness]["threadSettings"]["permissionMode"] == mode, value
        assert profile["harnesses"]["pi"] == {"threadSettings": {}}
        codex = profile["harnesses"]["codex"]["threadSettings"]
        assert {key: codex.get(key) for key in CODEX_POLICY} == CODEX_POLICY
        assert "sandboxPolicy" not in codex


def database(session):
    return session.profile / "chief-go-state-v1/state.sqlite"


def seed_legacy(session):
    with sqlite3.connect(database(session).as_uri() + "?mode=rw", uri=True) as db:
        settings = json.loads(db.execute("SELECT body FROM records WHERE key='settings'").fetchone()[0])
        chief = settings["moku"]["executionHarnesses"]["codex"]
        codex = copy.deepcopy(chief)
        codex["threadSettings"].update({"permissionMode": "ask-for-approval", "approvalPolicy": "never",
                                        "approvalsReviewer": "user", "sandbox": "danger-full-access"})
        profiles = {"harnessPreference": "codex", "harnesses": {
            "codex": codex,
            "claude": {"useDefaultThreadSettings": False, "threadSettings": {"model": "fixture", "permissionMode": "dontAsk"}},
            "opencode": {"useDefaultThreadSettings": False, "threadSettings": {
                "provider": "fixture", "model": "fixture", "agent": "build", "variant": "default", "permissionMode": "default"}},
            "pi": {"threadSettings": {}},
        }}
        values = roles(settings)
        values[TAG].update({"mode": "override", "enabled": False, **profiles})
        values[REPORT].update({"mode": "inherit", "enabled": True, "independent": profiles})
        settings["pluginEnabled"]["extension:tag"] = False
        db.execute("UPDATE records SET body=? WHERE key='settings'", (json.dumps(settings).encode(),))
    return settings, chief


def observed_executions(session, previous=()):
    with sqlite3.connect(database(session).as_uri() + "?mode=ro", uri=True) as db:
        rows = [json.loads(body) for (body,) in db.execute("SELECT body FROM records WHERE key GLOB 'private-session:*'")]
    completed = {}
    for session in rows:
        row = session["Record"]
        execution = row["observation"].get("latestExecution") or {}
        if execution.get("status") == "completed" and execution["executionId"] not in previous:
            completed[session["Ref"]["owner"]["pluginId"]] = row
    if not {"tag", "report"}.issubset(completed):
        return None
    evidence = {}
    for role in ("tag", "report"):
        row = completed[role]
        assert row["harnessId"] == "codex"
        actual = {key: row["settings"].get(key) for key in CODEX_POLICY}
        assert actual == CODEX_POLICY and "sandboxPolicy" not in row["settings"], row["settings"]
        evidence[role] = {"execution": row["observation"]["latestExecution"], "settings": actual}
    return evidence


def seed_legacy_sessions(session):
    with sqlite3.connect(database(session).as_uri() + "?mode=rw", uri=True) as db:
        rows = db.execute("SELECT key, body FROM records WHERE key GLOB 'private-session:*'").fetchall()
        owners = set()
        for key, body in rows:
            snapshot = json.loads(body)
            owner = snapshot["Ref"]["owner"]["pluginId"]
            if owner in ("tag", "report"):
                owners.add(owner)
                snapshot["Record"]["settings"].update({"permissionMode": "full-access", "approvalPolicy": "never",
                                                       "approvalsReviewer": "user", "sandbox": "danger-full-access"})
                db.execute("UPDATE records SET body=? WHERE key=?", (json.dumps(snapshot).encode(), key))
        assert owners == {"tag", "report"}


def journey(session):
    session.prepare()
    session.start()
    session.configure()
    session.stop(session.process, "runtime before legacy seed")
    legacy, chief = seed_legacy(session)
    session.start()
    reopened = session.runtime.state()["settings"]
    check_profiles(reopened, chief)
    save(session.output / "reopened.json", {id: roles(reopened)[id] for id in (TAG, REPORT)})

    session.peer.prepare_overview(count=1, project_count=1)
    secondary = session.root / "Secondary"
    secondary.mkdir()
    session.peer.collection_projects = [session.peer.overview_project, secondary]
    session.peer.allow_tag_response.clear()
    session.runtime.invoke("moku:submit", [{"input": {"parts": [{"kind": "text", "text": "BENCHMARK CREATE 1 task"}]}}])
    def created():
        if session.peer.failures:
            raise RuntimeError(session.peer.failures)
        return session.peer.receipts.get("bench_create_01")

    receipt = wait_for(created, bool, 45)
    thread = receipt["threadId"]
    session.peer.tagged_ids.add(thread)
    session.peer.allow_tag_response.set()

    def task():
        return next(row for row in session.runtime.state()["threads"] if row["id"] == thread)

    first = wait_for(task, lambda row: row.get("tags") and row["observation"]["latestExecution"]["status"] == "completed", 60)
    assert first["settings"]["permissionMode"] == "full-access"
    initial = wait_for(lambda: observed_executions(session), bool, 60)
    save(session.output / "after-upgrade.json", initial)

    state = session.runtime.state()
    draft = copy.deepcopy(state["settings"])
    old = roles(legacy)
    independent = old[REPORT]["independent"]
    values = roles(draft)
    values[TAG].clear()
    values[TAG].update({"mode": "inherit", "enabled": False, "independent": independent})
    values[REPORT].clear()
    values[REPORT].update({"mode": "override", **independent})
    draft["pluginEnabled"]["extension:tag"] = False
    saved = session.runtime.invoke("app:update-settings", [{
        "settings": draft, "expectedSettingsRevision": state["settingsRevision"]}])
    assert saved["status"] == "saved"
    check_profiles(saved["settings"], chief)
    save(session.output / "save.json", {id: roles(saved["settings"])[id] for id in (TAG, REPORT)})

    session.stop(session.process, "runtime before private-session seed")
    seed_legacy_sessions(session)
    session.start()
    session.runtime.invoke("thread:follow-up", [{"threadId": thread,
        "expectedExecutionId": first["observation"]["latestExecution"]["executionId"],
        "input": {"parts": [{"kind": "text", "text": "BENCH ITEM 01: E2E FOLLOWUP " + session.nonce}]}}])
    previous = {sample["execution"]["executionId"] for sample in initial.values()}
    save(session.output / "after-public-save.json", wait_for(lambda: observed_executions(session, previous), bool, 60))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    save(args.output / "artifacts.json", {"runtime": validate(args.runtime), "replaySHA256": sha256(Path(__file__))})
    with lease():
        session = Session(args.runtime.resolve(), args.output, uuid.uuid4().hex, lambda *_, **__: None)
        try:
            journey(session)
        finally:
            cleanup = session.close()
            save(args.output / "cleanup.json", cleanup)
        assert cleanup["ok"], cleanup
    print("Legacy Tag/Report settings, public saves and both native Codex role executions passed.")


if __name__ == "__main__":
    main()
