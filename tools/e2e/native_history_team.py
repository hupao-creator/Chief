#!/usr/bin/env python3
"""Replay the mounted history-to-team flow with isolated native sources."""
import argparse
from contextlib import ExitStack
from datetime import datetime, timedelta, timezone
import json
import re
from pathlib import Path
import shutil
import sqlite3
import subprocess
import threading
import uuid

from run import (
    Desktop, DesktopLease, ROOT, Session, completed, performance_lease, save,
    sha256, source_identity, validate, wait_for,
)
from peer import Peer
from provider import declared_tools


RECENT_MODEL = "zz-team-recent"
UNUSED_MODEL = "catalog-01"


def model_catalog(session):
    # Model discovery, history reads and dispatch still run through the native
    # CLI. Keep the used model after 40 selectable but unused catalog entries.
    raw = subprocess.check_output(["codex", "debug", "models", "--bundled"], cwd=session.root, env=session.env)
    template = next(m for m in json.loads(raw)["models"] if m["visibility"] == "list" and m["supported_in_api"])
    ids = [RECENT_MODEL] + [f"catalog-{i:02}" for i in range(1, 41)]
    catalog = session.root / "history-catalog.json"
    catalog.write_text(json.dumps({"models": [{**template, "slug": name, "display_name": name,
                                "priority": index + 1} for index, name in enumerate(ids)]}))
    config = session.root / "native/config.toml"
    config.write_text(f'model = "{RECENT_MODEL}"\nmodel_catalog_json = {json.dumps(str(catalog))}\n' + config.read_text())


class TeamPeer(Peer):
    def __init__(self, directory, nonce):
        self.teams = []
        self.outcome = "valid"
        self.release = threading.Event()
        self.release.set()
        super().__init__(directory, nonce)

    def respond(self, request):
        if self.model is None:
            # The direct CLI chooses its model before any Chief profile exists.
            self.model = request["model"]
        schema = request.get("text", {}).get("format", {}).get("schema", {})
        if "roles" not in schema.get("properties", {}):
            return super().respond(request)
        tools = declared_tools(request)
        assert not tools, f"team completion exposed tools: {tools}"
        texts = [part.get("text", "") for row in request["input"] if row.get("role") == "user"
                 for part in row["content"]]
        inputs = [text.split("<user>\n", 1)[1].split("\n</user>", 1)[0]
                  for text in texts if "<user>\n" in text]
        assert len(inputs) == 1, f"could not identify team evidence in {len(texts)} user text blocks"
        payload = json.loads(inputs[0])
        assert set(payload) == {"language", "evidence", "targets"}, payload
        assert all(set(row) in ({"id", "harness", "task"}, {"id", "harness", "task", "target"})
                   for row in payload["evidence"]), payload
        assert all(set(row) == {"id", "harness", "model"} for row in payload["targets"]), payload
        assert request["model"] == self.model, request["model"]
        self.teams.append(payload)
        self.request_count += 1
        self.request_context.hold = not self.release.is_set()
        first = payload["targets"][0]
        assert [(t["harness"], t["model"]) for t in payload["targets"]] == [("codex", {"model": RECENT_MODEL})], payload
        assert first["model"]["model"] == self.model, first
        assert all((row.get("target") == first["id"]) if row["harness"] == "codex" else "target" not in row
                   for row in payload["evidence"]), payload
        target = first["id"]
        ids = {row["harness"]: row["id"] for row in payload["evidence"]}
        roles = [{"name": "Release Reviewer", "whenToUse": "Review a release for regressions",
                  "target": target, "evidence": [ids["codex"], ids["claude"]]},
                 {"name": "Trace Investigator", "whenToUse": "Investigate failures using diagnostic traces",
                  "target": target, "evidence": [ids["pi"], ids["opencode"]]},
                 {"name": "Guide Editor", "whenToUse": "Edit product guides for clarity",
                  "target": target, "evidence": [ids["pi"]]}]
        if self.outcome == "badEvidence":
            roles[0]["evidence"] = ["missing"]
        elif self.outcome == "badTarget":
            roles[0]["target"] = "missing"

        def stream():
            while not self.release.wait(.1):
                if self.stopping.is_set():
                    return
            yield from self.response_events(json.dumps({"roles": roles}), None)
        return stream()


def jsonl(path, rows):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(row) + "\n" for row in rows))


def fixture_sources(session):
    root = session.root
    claude = root / "claude-settings"
    agent = root / "pi-agent"
    pi_sessions = root / "pi-custom-sessions"
    database = root / "external-opencode.db"
    helper = root / "fixture-bin"
    helper.mkdir()
    shutil.copy(ROOT / "tools/e2e/native-history/agy", helper / "agy")
    (helper / "agy").chmod(0o700)
    session.env.update(SHELL="/bin/sh", CLAUDE_CONFIG_DIR=str(claude), PI_CODING_AGENT_DIR=str(agent),
                       OPENCODE_DB=str(database), XDG_DATA_HOME=str(root / "native-data"),
                       PATH=str(helper) + ":" + session.env["PATH"],
                       HISTORY_FIXTURE=str(root))

    def claude_row(ident, text, **fields):
        return {"type": "user", "sessionId": ident, "userType": "external", "entrypoint": "cli",
                "message": {"role": "user", "content": text}, **fields}

    ident = str(uuid.uuid4())
    folder = claude / "projects" / "external-project"
    jsonl(folder / (ident + ".jsonl"), [
        claude_row(ident, "CLAUDE-EXTERNAL: Review a release checklist."),
        claude_row(ident, "FORBIDDEN CLAUDE META", isMeta=True),
        claude_row(ident, "FORBIDDEN CLAUDE SIDECHAIN", isSidechain=True),
        claude_row(ident, [{"type": "tool_result", "content": "FORBIDDEN CLAUDE TOOL"},
                           {"type": "text", "text": "FORBIDDEN CLAUDE TOOL WRAPPER"}]),
    ])
    owned = str(uuid.uuid4())
    row = claude_row(owned, "FORBIDDEN CLAUDE CHIEF")
    row["entrypoint"] = "chief-desktop"
    jsonl(folder / (owned + ".jsonl"), [row, claude_row(owned, "FORBIDDEN CLAUDE MIXED")])
    jsonl(folder / ident / "subagents/agent-hidden.jsonl", [
        claude_row("agent-hidden", "FORBIDDEN CLAUDE SUBAGENT")])

    agent.mkdir()
    (agent / "settings.json").write_text(json.dumps({"sessionDir": str(pi_sessions)}))

    def pi_message(ident, parent, role, text):
        return {"type": "message", "id": ident, "parentId": parent,
                "message": {"role": role, "content": [{"type": "text", "text": text}]}}

    jsonl(pi_sessions / "sample.jsonl", [
        {"type": "session", "version": 3, "id": str(uuid.uuid4()), "cwd": str(root)},
        pi_message("a", None, "user", "PI-ROOT: Diagnose a build failure."),
        pi_message("b", "a", "user", "FORBIDDEN PI ABANDONED BRANCH"),
        pi_message("c", "a", "user", "PI-CURRENT: Follow the failure through its logs."),
        pi_message("d", "c", "toolResult", "FORBIDDEN PI TOOL"),
    ])
    jsonl(pi_sessions / "older-linear.jsonl", [
        {"type": "session", "id": str(uuid.uuid4())},
        {"type": "message", "message": {"role": "user", "content": "PI-LEGACY: Explain the build failure."}},
        {"type": "message", "message": {"role": "hookMessage", "content": "FORBIDDEN PI OLD HOOK"}},
    ])
    jsonl(pi_sessions / "child.jsonl", [
        {"type": "session", "version": 3, "id": str(uuid.uuid4()), "parentSession": "sample.jsonl"},
        pi_message("z", None, "user", "FORBIDDEN PI CHILD SESSION"),
    ])
    jsonl(agent / "sessions" / "wrong-root.jsonl", [
        {"type": "session", "version": 3, "id": str(uuid.uuid4())},
        pi_message("x", None, "user", "FORBIDDEN PI DEFAULT PATH"),
    ])

    with sqlite3.connect(database) as db:
        db.executescript("""
            CREATE TABLE session_v2(id TEXT, parent_id TEXT, fork_session_id TEXT, time_updated INTEGER);
            CREATE TABLE session_message(id TEXT, session_id TEXT, type TEXT, seq INTEGER, data TEXT);
            CREATE TABLE session(id TEXT, parent_id TEXT, time_updated INTEGER);
            CREATE TABLE message(id TEXT, session_id TEXT, time_created INTEGER, data TEXT);
            CREATE TABLE part(id TEXT, session_id TEXT, message_id TEXT, data TEXT);
            INSERT INTO session_v2 VALUES ('external-new',NULL,NULL,10), ('child','external-new',NULL,20),
                ('owned',NULL,NULL,30);
            INSERT INTO session VALUES ('external-old',NULL,10);
        """)
        for sid, kind, seq, data in [
            ("external-new", "user", 1, {"text": "OPENCODE-V2: Investigate a regression."}),
            ("external-new", "assistant", 2, {"text": "FORBIDDEN OPENCODE ASSISTANT"}),
            ("external-new", "synthetic", 3, {"text": "FORBIDDEN OPENCODE SYNTHETIC"}),
            ("child", "user", 1, {"text": "FORBIDDEN OPENCODE CHILD"}),
            ("owned", "user", 1, {"text": "FORBIDDEN OPENCODE CHIEF", "metadata": {"chiefExecutionId": "fixture"}}),
            ("owned", "user", 2, {"text": "FORBIDDEN OPENCODE MIXED"}),
        ]:
            db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", (f"{sid}-{seq}", sid, kind, seq, json.dumps(data)))
        db.execute("INSERT INTO message VALUES ('legacy','external-old',1,?)", (json.dumps({"role": "user"}),))
        for ident, data in [
            ("p1", {"type": "text", "text": "OPENCODE-V1: Verify the release changes."}),
            ("p2", {"type": "text", "text": "FORBIDDEN OPENCODE INJECTED", "synthetic": True}),
            ("p3", {"type": "tool", "text": "FORBIDDEN OPENCODE TOOL"}),
        ]:
            db.execute("INSERT INTO part VALUES (?,'external-old','legacy',?)", (ident, json.dumps(data)))
    return claude, pi_sessions, database


def controls(state):
    return {c["id"].removeprefix("orchestration."): c for c in state.get("settings", {}).get("controls", [])
            if c["id"].startswith("orchestration.")}


def operate(desktop, key, expected=True):
    state = desktop.stable(lambda s: key in controls(s) and not controls(s)[key]["pending"])
    control = controls(state)[key]
    assert control["enabled"] and (expected is True or control["value"] == expected), control
    return desktop.request({"name": "settings.control", "controlId": control["id"], "handle": control["handle"],
                            "operation": "activate", "value": None})


def open_roles(desktop):
    desktop.request({"name": "settings.open"})
    desktop.stable(lambda s: s["page"] == "settings" and "orchestration" in s["settingsSections"])
    desktop.request({"name": "settings.select", "section": "orchestration"})


def launch_desktop(session, app):
    socket = session.root / "ui.sock"
    socket.unlink(missing_ok=True)
    session.app = session.spawn([app, "--runtime", session.binary, "--data-dir", session.profile,
        "--automation-socket", socket, "--benchmark-scenario", "overview"], "app")
    wait_for(socket.exists, bool, 40)
    desktop = Desktop(session)
    desktop.stable(lambda s: s["page"] == "overview" and s["runtimeAvailable"])
    return desktop


def review(desktop, session):
    runtime, peer = session.runtime, session.peer
    open_roles(desktop)
    peer.release.clear()
    operate(desktop, "role.team.build")
    try:
        wait_for(lambda: len(peer.teams), lambda n: n == 1, 35)
        mounted = desktop.stable(lambda s: "role.cancelGeneration" in controls(s))
        assert "role.team.build" not in controls(mounted), controls(mounted)
        assert not runtime.state()["settings"]["moku"].get("taskRoles")
        operate(desktop, "role.cancelGeneration")
        desktop.stable(lambda s: controls(s).get("role.team.build", {}).get("enabled"))
    finally:
        peer.release.set()

    peer.outcome = "badEvidence"
    operate(desktop, "role.team.build")
    desktop.stable(lambda s: "role.team.retry" in controls(s))
    assert "role.team.add" not in controls(desktop.request())
    peer.outcome = "badTarget"
    operate(desktop, "role.team.retry")
    wait_for(lambda: len(peer.teams), lambda n: n == 3, 35)
    desktop.stable(lambda s: "role.team.retry" in controls(s))
    assert "role.team.add" not in controls(desktop.request())

    peer.outcome = "valid"
    (session.root / "agy-unavailable").touch()
    operate(desktop, "role.team.retry")
    desktop.stable(lambda s: all(f"role.team.select.{i}" in controls(s) for i in range(3)))
    assert not runtime.state()["settings"]["moku"].get("taskRoles")
    operate(desktop, "role.team.select.2")
    assert controls(desktop.stable())["role.team.select.2"]["value"] is False
    operate(desktop, "role.team.add")
    desktop.stable(lambda s: sum(k.startswith("role.edit.") for k in controls(s)) == 2)
    revision = runtime.state()["settingsRevision"]
    desktop.request({"name": "settings.close"})
    state = wait_for(runtime.state, lambda s: s["settingsRevision"] > revision and
                     len(s["settings"]["moku"].get("taskRoles", [])) == 2, 30)
    return state["settings"]["moku"]["taskRoles"]


def seed_codex(session):
    env = dict(session.env)
    binary = shutil.which("codex", path=env["PATH"])
    assert binary
    for origin, task in [("codex_cli_rs", "CODEX-EXTERNAL: BENCH ITEM 01: Compare migration plans."),
                         ("chief_desktop", "FORBIDDEN CODEX CHIEF: BENCH ITEM 01")]:
        env["CODEX_INTERNAL_ORIGINATOR_OVERRIDE"] = origin
        result = subprocess.run([binary, "exec", "--skip-git-repo-check", task],
                                env=env, cwd=session.root, capture_output=True, text=True, timeout=45)
        assert result.returncode == 0, result.stderr
    save(session.output / "codex-source.json", {"cli": binary, "sha256": sha256(Path(binary)),
         "version": subprocess.check_output([binary, "--version"], env=env, text=True).strip()})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("app", "runtime", "output", "desktop-lease"):
        parser.add_argument("--" + key, type=Path, required=True)
    parser.add_argument("--desktop-owner", required=True)
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(mode=0o700, parents=True)
    source = source_identity()
    for path in ("tools/e2e/native_history_team.py", "tools/e2e/native-history/agy"):
        source["files"][path] = sha256(ROOT / path)
    save(output / "source.json", source)
    app, binary = args.app.resolve(), args.runtime.resolve()
    save(output / "artifacts.json", {"runtime": validate(binary), "app": validate(app)})
    with performance_lease(), ExitStack() as stack:
        lease = DesktopLease(args.desktop_lease, args.desktop_owner)
        stack.callback(lease.close)
        save(output / "desktop-lease.json", lease.acquire())
        session = Session(binary, output, uuid.uuid4().hex, lambda *_args, **_fields: None)
        desktop = None
        try:
            session.prepare()
            session.peer.close()
            session.peer = TeamPeer(session.root, session.nonce)
            # The fresh native configuration originally referenced Session's peer.
            config = session.root / "native/config.toml"
            config.write_text(re.sub(r'http://127\.0\.0\.1:\d+', session.peer.url, config.read_text()))
            for key in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"):
                session.env[key] = session.peer.url
            external = fixture_sources(session)
            model_catalog(session)
            seed_codex(session)
            session.start()
            session.configure()
            runtime = session.runtime
            state = runtime.state()
            for harness in ("claude", "pi", "opencode"):
                state["settings"]["pluginEnabled"]["harness:" + harness] = True
            state["settings"]["harnesses"]["codex"]["threadSettings"]["model"] = UNUSED_MODEL
            saved = runtime.invoke("app:update-settings", [
                {"settings": state["settings"], "expectedSettingsRevision": state["settingsRevision"]}])
            assert saved["status"] == "saved", saved
            assert not state["settings"]["moku"].get("taskRoles")
            assert all(row.get("moku") and not row.get("transcript") and
                       not row.get("observation", {}).get("latestExecution") for row in state["threads"])
            options = {key: value for key, value in state["settings"]["moku"]["executionHarnesses"]["codex"]["threadSettings"].items()
                       if key in ("model", "thinking", "serviceTier")}
            request = {"language": "en", "targets": [{"harnessId": "codex", "options": options}]}
            assert runtime.invoke("role:recommend-team", [{**request, "targetHarnessIds": []}]) == {"status": "noTargets"}
            runtime.invoke("harness:settings-presentation", [{"scope": "global", "harnessId": "codex"}])
            invalid = {**request, "targets": [{"harnessId": "codex", "options": {"model": RECENT_MODEL}}]}
            assert runtime.invoke("role:recommend-team", [invalid]) == {"status": "noTargets"}
            choices = [row["model"] for row in runtime.invoke("harness:dispatch-options", [])["codex"]]
            assert UNUSED_MODEL in choices and choices.index(RECENT_MODEL) >= 32, choices
            desktop = launch_desktop(session, app)
            roles = review(desktop, session)
            tasks = {row["task"].split(":")[0] for row in session.peer.teams[0]["evidence"]}
            assert tasks == {"CODEX-EXTERNAL", "CLAUDE-EXTERNAL", "PI-ROOT", "PI-CURRENT",
                             "OPENCODE-V1", "OPENCODE-V2", "AGY-EXTERNAL", "PI-LEGACY"}, session.peer.teams[0]
            assert all("FORBIDDEN" not in json.dumps(payload) for payload in session.peer.teams)
            assert "agy" not in {row["harness"] for row in session.peer.teams[-1]["evidence"]}
            assert all(role["harnessId"] == "codex" and role["id"] == str(uuid.UUID(role["id"])) for role in roles)
            desktop.close()
            desktop = None
            session.stop(session.app, "app")
            session.stop(session.process, "runtime")
            session.start()
            assert runtime.state()["settings"]["moku"]["taskRoles"] == roles
            desktop = launch_desktop(session, app)
            open_roles(desktop)
            desktop.stable(lambda s: all("role.edit." + row["id"] in controls(s) for row in roles))
            revision = runtime.state()["settingsRevision"]
            role = roles[0]
            operate(desktop, "role.edit." + role["id"])
            editor = desktop.stable(lambda s: "role.whenToUse" in controls(s))
            control = controls(editor)["role.whenToUse"]
            purpose = "Review release changes and sign-off notes"
            desktop.request({"name": "settings.control", "controlId": control["id"], "handle": control["handle"],
                             "operation": "set", "value": purpose})
            desktop.stable(lambda s: controls(s).get("role.whenToUse", {}).get("value") == purpose)
            operate(desktop, "role.finish")
            operate(desktop, "role.team.build")
            preview = desktop.stable(lambda s: all(f"role.team.select.{i}" in controls(s) for i in range(3)))
            assert all(not controls(preview)[f"role.team.select.{i}"]["enabled"] for i in (0, 1))
            operate(desktop, "role.team.add")
            desktop.request({"name": "settings.close"})
            desktop.stable(lambda s: s["page"] == "overview")
            saved = wait_for(runtime.state, lambda s: s["settingsRevision"] > revision and
                             len(s["settings"]["moku"].get("taskRoles", [])) == 3, 30)
            final_roles = saved["settings"]["moku"]["taskRoles"]
            assert final_roles[:2] == [{**role, "whenToUse": purpose}, roles[1]], final_roles

            session.peer.creation_arguments = lambda _: {
                "prompt": "BENCH ITEM 01: FORBIDDEN CHIEF-DISPATCHED TASK",
                "worktree": False, "roleId": role["id"]}
            runtime.invoke("moku:submit", [{"input": {"parts": [
                {"kind": "text", "text": "BENCHMARK CREATE: FORBIDDEN CHIEF COORDINATOR TASK"}]}}])
            receipt = wait_for(lambda: session.peer.receipts.get("bench_create_01"), bool, 60)
            dispatched = completed(session, receipt["threadId"], receipt["executionId"])
            assert dispatched["harnessId"] == role["harnessId"]
            for key in ("model", "thinking", "serviceTier"):
                assert dispatched["settings"][key] == role["options"][key], (key, dispatched["settings"])

            # The newest native session and its file stay current while the
            # model observation on its actual turn changes. No usable route
            # means no completion, including when the user retries.
            rollout, = [p for p in (session.root / "native/sessions").rglob("*.jsonl")
                        if json.loads(p.open().readline())["payload"].get("originator") == "codex_cli_rs"]
            original = rollout.read_bytes()
            rows = [json.loads(line) for line in original.splitlines()]
            contexts = [r for r in rows if r["type"] == "turn_context"]
            assert contexts and all(r["payload"]["model"] == RECENT_MODEL for r in contexts)
            no_match = {}
            before = len(session.peer.teams)
            now = datetime.now(timezone.utc)
            try:
                for case, at, model in [("old", now-timedelta(days=90), RECENT_MODEL),
                                        ("future", now+timedelta(days=1), RECENT_MODEL),
                                        ("unpublished", now, "retired-model"), ("unknown", now, "")]:
                    for row in contexts:
                        row["timestamp"] = at.isoformat()
                        row["payload"]["model"] = model
                    jsonl(rollout, rows)
                    no_match[case] = runtime.invoke("role:recommend-team", [request])
                    assert no_match[case]["status"] == "noRecentModels" and len(session.peer.teams) == before, no_match
                    if case == "old":
                        open_roles(desktop)
                        operate(desktop, "role.team.build")
                        preview = desktop.stable(lambda s: "role.team.retry" in controls(s))
                        assert "role.team.add" not in controls(preview) and len(session.peer.teams) == before
                        operate(desktop, "role.team.dismiss")
                        desktop.request({"name": "settings.close"})
                        desktop.stable(lambda s: s["page"] == "overview")
            finally:
                rollout.write_bytes(original)

            # Switch only fixture inputs. Chief's persisted tasks remain in the
            # same profile and the seeded Chief-origin native rollout stays.
            (session.root / "agy-unavailable").unlink()
            (session.root / "agy-empty").touch()
            for path in external:
                path.rename(path.with_name(path.name + ".removed"))
            for rollout in (session.root / "native/sessions").rglob("*.jsonl"):
                first = json.loads(rollout.open().readline())
                if first.get("payload", {}).get("originator") == "codex_cli_rs":
                    rollout.rename(rollout.with_suffix(".removed"))
            before = len(session.peer.teams)
            reverse = runtime.invoke("role:recommend-team", [request])
            assert reverse["status"] == "noHistory" and len(session.peer.teams) == before, reverse
            save(output / "team-evidence.json", {"catalog": choices, "noRecentModels": no_match, "requests": session.peer.teams, "rolesAfterColdStart": roles, "rolesAfterAppend": final_roles,
                 "dispatch": {"receipt": receipt, "settings": dispatched["settings"]}, "chiefOnly": reverse})
        finally:
            if desktop:
                desktop.close()
            save(output / "team-requests.json", session.peer.teams)
            cleanup = session.close()
            save(output / "cleanup.json", cleanup)
        assert cleanup["ok"], cleanup
    print(output / "team-evidence.json")


if __name__ == "__main__":
    main()
