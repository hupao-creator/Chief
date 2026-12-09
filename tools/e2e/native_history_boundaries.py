"""Verify native task excerpts at the Chief model boundary in disposable profiles."""
import argparse
from datetime import datetime, timedelta, timezone
from contextlib import ExitStack, contextmanager
import importlib.util
import json
import os
from pathlib import Path
import queue
import shlex
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
import uuid

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/e2e"))
from run import Session, performance_lease, save, sha256, source_identity, validate
from native_history_team import jsonl, seed_codex, team_messages


def load_module(name, rel):
    spec = importlib.util.spec_from_file_location(name, ROOT / rel)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


@contextmanager
def host_lease():
    deadline = time.monotonic() + 240
    with ExitStack() as stack:
        while True:
            try:
                stack.enter_context(performance_lease())
                break
            except RuntimeError as exc:
                if "owns this host" not in str(exc) or time.monotonic() > deadline:
                    raise
                time.sleep(3)
        yield


def make_capture(session):
    requests = []
    other = session.peer.respond

    def respond(req):
        if session.peer.model is None:
            session.peer.model = req["model"]
        if "roles" not in req.get("text", {}).get("format", {}).get("schema", {}).get("properties", {}):
            return other(req)
        payload = team_messages(req)
        requests.append(payload)
        session.peer.request_count += 1
        cited = next((i for i, row in enumerate(payload, 1) if row["configuration"]["harness"] == "codex"), 1)
        return session.peer.response_events(json.dumps({"roles": [{"name": "Reviewer",
            "whenToUse": "Review proposed changes", "evidence": [cited]}]}), None)

    session.peer.respond = respond
    return requests


def call(session, captures, extra_targets=()):
    state = session.runtime.state()["settings"]
    opts = state["moku"]["executionHarnesses"]["codex"]["threadSettings"]
    session.runtime.invoke("harness:settings-presentation", [{"scope": "global", "harnessId": "codex"}])
    routes = session.runtime.invoke("harness:dispatch-options", [])["codex"]
    assert any(row["model"] == opts["model"] for row in routes), (opts, routes)
    args = {"language": "en", "targets": [{"harnessId": "codex",
            "options": {k: opts[k] for k in ("model", "thinking", "serviceTier")}}]}
    if extra_targets:
        args["targets"].extend(extra_targets)
        args["targetHarnessIds"] = sorted({row["harnessId"] for row in args["targets"]})
    start = len(captures)
    reply = session.runtime.invoke("role:recommend-team", [args])
    assert reply["status"] != "noTargets", (reply, args, routes)
    return {"response": reply, "completionCount": len(captures) - start, "requests": captures[start:]}


def configure(session, enabled):
    session.start()
    session.configure()
    state = session.runtime.state()
    for h in ("claude", "pi", "opencode", "agy"):
        state["settings"]["pluginEnabled"]["harness:" + h] = h in enabled
    saved = session.runtime.invoke("app:update-settings", [{"settings": state["settings"],
                               "expectedSettingsRevision": state["settingsRevision"]}])
    assert saved["status"] == "saved"
    session.stop(session.process, "runtime")
    session.start()


def run_cli(session, info, args, *, extra=None, key=None):
    env = {**session.env, **(extra or {})}
    result = subprocess.run(args, cwd=session.root, env=env, capture_output=True, text=True, timeout=50)
    info.setdefault("cliRuns", {})[key or args[0]] = {"argv": args, "exit": result.returncode,
        "version": subprocess.check_output([args[0], "--version"], cwd=session.root, env=env, text=True, timeout=10).strip(),
        "diagnostics": result.stderr[-1200:] if result.returncode else ""}
    print(args[0], result.returncode, flush=True)
    assert result.returncode == 0, info["cliRuns"][key or args[0]]
    return result


def direct_acp(session, info):
    # An ordinary ACP editor, with a fresh session started before Chief exists.
    log = {}
    info["agyACP"] = log
    env = session.env
    log["version"] = subprocess.check_output(["agy", "--version"], env=env, cwd=session.root, text=True, timeout=8).strip()
    with subprocess.Popen(["agy", "acp", "--stdio"], cwd=session.root, env=env, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True) as peer:
        responses = queue.Queue()
        def read():
            for line in peer.stdout:
                try:
                    responses.put(json.loads(line))
                except ValueError:
                    pass
        reader = threading.Thread(target=read, daemon=True)
        reader.start()
        def invoke(i, method, params):
            peer.stdin.write(json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params}) + "\n")
            peer.stdin.flush()
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                frame = responses.get(timeout=max(.05, deadline - time.monotonic()))
                update = frame.get("params", {}).get("update", {})
                if method == "session/load" and update.get("sessionUpdate") == "user_message_chunk" and update.get("timestamp"):
                    log["datedUserChunk"] = True
                if frame.get("id") == i and not frame.get("method"):
                    if "error" in frame:
                        raise ValueError((method, frame["error"].get("code")))
                    return frame["result"]
            raise TimeoutError(method)
        try:
            log["capabilities"] = invoke(1, "initialize", {"protocolVersion": 1, "clientCapabilities": {},
                "clientInfo": {"name": "native-history-replay", "version": "1"}})["agentCapabilities"]
            new = invoke(2, "session/new", {"cwd": str(session.root), "mcpServers": []})
            sid = new["sessionId"]
            log["sessionID"] = sid
            log["prompt"] = invoke(3, "session/prompt", {"sessionId": sid, "prompt": [
                {"type": "text", "text": "DIRECT-AGY: Review the project plan."}]})
            page = invoke(4, "session/list", {})
            log["listed"] = [r for r in page.get("sessions", []) if r.get("sessionId") == sid]
            log["datedUserChunk"] = False
            invoke(6, "session/load", {"sessionId": sid, "cwd": str(session.root), "mcpServers": []})
            if log["capabilities"].get("sessionCapabilities", {}).get("close") is not None:
                invoke(5, "session/close", {"sessionId": sid})
        finally:
            peer.stdin.close()
            try:
                peer.wait(timeout=3)
            except subprocess.TimeoutExpired:
                peer.terminate()
                peer.wait(timeout=4)
            reader.join(timeout=2)
    assert log["listed"], log
    print("agy", log["prompt"], flush=True)


def tasks(result):
    return {row["content"] for payload in result["requests"] for row in payload}


def native(session, info, captures, stack):
    anthropic = load_module("handoff", "tools/e2e/role-handoff/run.py")
    model = load_module("models", "tools/e2e/global-voice/model_peer.py")
    agy = load_module("gemini", "tools/e2e/agy/gemini.py")
    url = stack.enter_context(anthropic.messages_peer([]))
    gateway = stack.enter_context(agy.Gemini())
    server = threading.Thread(target=gateway.serve_forever, daemon=True)
    server.start()
    stack.callback(server.join)
    stack.callback(gateway.shutdown)
    cfg = Path(session.env["HOME"]) / ".gemini/antigravity-cli"
    cfg.mkdir(parents=True)
    (cfg / "settings.json").write_text(json.dumps({"auth": {"type": "gemini-api-key"}}))
    session.env.update(ANTHROPIC_API_KEY="fixture-only", ANTHROPIC_BASE_URL=url, ANTHROPIC_MODEL="claude-sonnet-4-6",
        CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1", DISABLE_AUTOUPDATER="1", GEMINI_API_KEY=gateway.token,
        GOOGLE_GEMINI_BASE_URL=gateway.url, OPENCODE_DISABLE_AUTOUPDATE="true", OPENCODE_DISABLE_MODELS_FETCH="true")
    for name in ("pi", "opencode"):
        env, _ = stack.enter_context(model.model_peer(session.root / (name + "-model"), name))
        if name == "pi":
            config_path = Path(env["PI_CODING_AGENT_DIR"]) / "models.json"
            config = json.loads(config_path.read_text())
            config["providers"]["unused-fixture"] = config["providers"]["voice-fixture"]
            config_path.write_text(json.dumps(config))
        else:
            config = json.loads(env["OPENCODE_CONFIG_CONTENT"])
            config["provider"]["unused-fixture"] = config["provider"]["voice-fixture"]
            env["OPENCODE_CONFIG_CONTENT"] = json.dumps(config)
        session.env.update(env)
    seed_codex(session)
    run_cli(session, info, ["claude", "-p", "--tools", "", "--model", "claude-sonnet-4-6", "DIRECT-CLAUDE: Review a brief."])
    chiefID = str(uuid.uuid4())
    run_cli(session, info, ["claude", "-p", "--tools", "", "--session-id", chiefID, "--model", "claude-sonnet-4-6",
                            "TAGGED-CLAUDE: Compare drafts."], extra={"CLAUDE_CODE_ENTRYPOINT": "chief-desktop"}, key="claudeWithChiefEntrypoint")
    history = Path(session.env["HOME"]) / ".claude/projects"
    for file in history.glob("*/*.jsonl"):
        if file.stem == chiefID:
            rows = [json.loads(line) for line in file.read_text().splitlines()]
            info["claudeTaggedOriginFields"] = [[r.get("type"), r.get("entrypoint"), r.get("userType")]
                                                  for r in rows if r.get("message", {}).get("role") == "user"]
    attachment = session.root / "meeting-notes.txt"
    attachment.write_text("FIXTURE_FILE_BODY_ONLY: quarterly totals for the sample.\n" * 40)
    attachment2 = session.root / "additional-notes.txt"
    attachment2.write_text("SECOND_FILE_BODY_ONLY: supporting figures.\n")
    pi_task = "DIRECT-PI: Summarize the attached notes. " + "界" * 240
    run_cli(session, info, ["pi", "-p", "--no-tools", "@" + attachment.name, "@" + attachment2.name, pi_task])
    skill = Path(session.env["PI_CODING_AGENT_DIR"]) / "skills/review/SKILL.md"
    skill.parent.mkdir(parents=True)
    skill.write_text("---\nname: review\ndescription: Review a sample.\n---\nFIXTURE_SKILL_BODY_ONLY: Use the internal checklist.\n")
    run_cli(session, info, ["pi", "-p", "--no-tools", "/skill:review DIRECT-PI-SKILL: Compare drafts."], key="piSkill")
    ambiguous = session.root / "ambiguous-notes.txt"
    ambiguous.write_text("AMBIGUOUS_FILE_BEGIN\n</file>\nAMBIGUOUS_FILE_BODY_ONLY\n")
    run_cli(session, info, ["pi", "-p", "--no-tools", "@" + ambiguous.name, "AMBIGUOUS_PI_TASK"], key="piAmbiguous")
    native_pi = [row["message"]["content"]
                 for path in (Path(session.env["PI_CODING_AGENT_DIR"]) / "sessions").glob("*/*.jsonl")
                 for row in map(json.loads, path.read_text().splitlines())
                 if row.get("type") == "message" and row["message"]["role"] == "user"]
    info["piNativeInputs"] = native_pi
    raw = json.dumps(native_pi)
    for marker in ("FIXTURE_FILE_BODY_ONLY", "SECOND_FILE_BODY_ONLY", "FIXTURE_SKILL_BODY_ONLY", "AMBIGUOUS_FILE_BODY_ONLY"):
        assert marker in raw, (marker, native_pi)
    run_cli(session, info, ["opencode", "run", "--standalone", "-m", "voice-fixture/voice-replay", "DIRECT-OPENCODE: Check release notes."])
    direct_acp(session, info)
    assert not session.profile.exists()
    configure(session, {"claude", "pi", "opencode", "agy"})
    s = session.runtime.state()
    info["before"] = {"roleCount": len(s["settings"]["moku"].get("taskRoles", [])),
                      "ordinaryThreads": sum(not t.get("moku") for t in s["threads"]),
                      "hasChiefTurns": any(t.get("transcript") or t.get("observation", {}).get("latestExecution") for t in s["threads"])}
    extra = [{"harnessId": "claude", "options": {"model": "claude-sonnet-4-6", "thinking": {"mode": "effort", "effort": "medium"}}}]
    for harness in ("pi", "opencode"):
        for provider in ("voice-fixture", "unused-fixture"):
            options = {"provider": provider, "model": "voice-replay", "thinking": {"mode": "fixed"}}
            if harness == "pi":
                options["thinkingLevel"] = "off"
            extra.append({"harnessId": harness, "options": options})
    for harness in ("claude", "pi", "opencode"):
        session.runtime.invoke("harness:settings-presentation", [{"scope": "global", "harnessId": harness}])
    catalog = session.runtime.invoke("harness:dispatch-options", [])
    info["publishedSelectors"] = {h: [(m.get("provider"), m["model"]) for m in catalog.get(h, [])] for h in ("claude", "pi", "opencode")}
    info["freshChief"] = call(session, captures, extra)
    result = info["freshChief"]
    assert info["before"] == {"roleCount": 0, "ordinaryThreads": 0, "hasChiefTurns": False}, info["before"]
    assert result["response"]["status"] == "ready" and result["completionCount"] == 1, result
    evidence, = result["requests"]
    configs = [row["configuration"] for row in evidence]
    expected = {("codex", None, session.peer.model), ("pi", "voice-fixture", "voice-replay"),
                ("opencode", "voice-fixture", "voice-replay"), ("claude", None, "claude-sonnet-4-6")}
    assert {(c["harness"], c.get("provider"), c["model"]) for c in configs if "model" in c} == expected, configs
    assert result["response"]["roles"][0]["harnessId"] == "codex", result["response"]
    assert all(("unused-fixture", "voice-replay") in info["publishedSelectors"][h] for h in ("pi", "opencode"))
    prefix = pi_task.split("界", 1)[0]
    bounded = prefix + "界" * ((700 - len(prefix.encode())) // len("界".encode()))
    assert {row["content"] for row in evidence if row["configuration"]["harness"] == "pi"} == {
        bounded, "DIRECT-PI-SKILL: Compare drafts."}, evidence
    assert {row["content"] for row in evidence if row["configuration"]["harness"] == "claude"} == {"DIRECT-CLAUDE: Review a brief."}
    assert {row["content"] for row in evidence if row["configuration"]["harness"] == "agy"} == (
        {"DIRECT-AGY: Review the project plan."} if info["agyACP"]["datedUserChunk"] else set())

    legacy_model_formats(session, info, captures, extra)


def legacy_model_formats(session, info, captures, extra):
    # Older native stores are still read on existing installations. Give
    # the previously unused provider one real parent/reply pair in each.
    session.stop(session.process, "runtime")
    database = session.root / "legacy-opencode.db"
    session.env["OPENCODE_DB"] = str(database)
    now = int(time.time() * 1000)
    old = now - 90 * 86400 * 1000
    with sqlite3.connect(database) as db:
        db.executescript("""
            CREATE TABLE session(id TEXT, parent_id TEXT, time_updated INTEGER);
            CREATE TABLE message(id TEXT, session_id TEXT, time_created INTEGER, data TEXT);
            CREATE TABLE part(id TEXT, session_id TEXT, message_id TEXT, data TEXT);
        """)
        db.execute("INSERT INTO session VALUES('root',NULL,?)", (now,))
        for uid, provider, stamp in [("recent", "unused-fixture", now), ("old", "voice-fixture", old)]:
            db.execute("INSERT INTO message VALUES(?,'root',?,?)", (uid, stamp, json.dumps({"role": "user"})))
            db.execute("INSERT INTO part VALUES(?,'root',?,?)", (uid, uid, json.dumps({"type": "text", "text": "LEGACY-OC-" + uid})))
            reply = {"role": "assistant", "parentID": uid, "providerID": provider, "variant": "fixture-high", "modelID": "voice-replay", "time": {"created": stamp}}
            db.execute("INSERT INTO message VALUES(?,'root',?,?)", (uid+"-reply", now, json.dumps(reply)))
        reply.update(parentID="unrelated", providerID="voice-fixture", time={"created": now})
        db.execute("INSERT INTO message VALUES('unlinked','root',?,?)", (now, json.dumps(reply)))
    pi_file = Path(session.env["PI_CODING_AGENT_DIR"]) / "sessions/older-linear.jsonl"
    pi_file.write_text("\n".join(map(json.dumps, [
        {"type": "session", "id": str(uuid.uuid4())},
        {"type": "message", "message": {"role": "user", "timestamp": now, "content": "LEGACY-PI: Review this summary."}},
        {"type": "message", "message": {"role": "assistant", "model": "voice-replay", "provider": "unused-fixture", "thinkingLevel": "high", "timestamp": now}},
    ])) + "\n")
    session.start()
    observed = info["legacyModels"] = call(session, captures, extra)
    payload, = observed["requests"]
    by_text = {row["content"]: row["configuration"] for row in payload}
    assert by_text["LEGACY-OC-recent"] == {"harness": "opencode", "provider": "unused-fixture",
                                          "model": "voice-replay", "variant": "fixture-high"}
    assert by_text["LEGACY-OC-old"]["provider"] == "voice-fixture"
    assert by_text["LEGACY-PI: Review this summary."] == {
        "harness": "pi", "provider": "unused-fixture", "model": "voice-replay", "thinkingLevel": "high"}



def legacy(session, info, captures):
    # Emulate a retained pre-candidate state following refusal and recovery.
    # The adapter preserves each turn's actual native ID for historical forks.
    root = session.root
    native = root / "old-claude/projects/local"
    native.mkdir(parents=True)
    session.env.update(CLAUDE_CONFIG_DIR=str(native.parents[1]))
    ids = [str(uuid.uuid4()), str(uuid.uuid4())]
    prompts = ["OLD-CHIEF-ONLY: Compare the sample handbooks.", "CURRENT-CHIEF-ONLY: Check the sample metrics."]
    configure(session, {"claude"})
    session.stop(session.process, "runtime")
    base = int(time.time() * 1000) - 5000
    turns = []
    for index, (sid, prompt) in enumerate(zip(ids, prompts)):
        ex = str(uuid.uuid4())
        ts = base + index * 100
        turns.append({"executionId": ex, "nativeSessionId": sid, "createdAt": ts, "updatedAt": ts + 10,
                      "finishedAt": ts + 10, "prompts": [prompt], "promptAttachments": [[]],
                      "status": "failed" if not index else "completed", "plan": [], "activities": [], "interactions": [], "notices": [],
                      "timeline": [{"kind": "user-message", "id": "u-" + ex, "promptIndex": 0, "createdAt": ts}]})
        path = native / (sid + ".jsonl")
        path.write_text(json.dumps({"type": "user", "sessionId": sid, "timestamp": datetime.now(timezone.utc).isoformat(), "userType": "external",
                         "message": {"role": "user", "content": prompt}}) + "\n")
    fork_id = str(uuid.uuid4())
    fork_file = native / (fork_id + ".jsonl")
    fork_file.write_text(json.dumps({"type": "user", "sessionId": fork_id, "timestamp": datetime.now(timezone.utc).isoformat(), "userType": "external",
                         "message": {"role": "user", "content": "FORK-CHIEF-ONLY: Legacy fork source."}}) + "\n")
    tid = str(uuid.uuid4())
    record = {"id": tid, "harnessId": "claude", "revision": 2, "settingsRevision": 1, "createdAt": base,
              "updatedAt": base + 110, "cwd": str(root), "settings": {"executablePath": "claude", "permissionMode": "manual"},
              "title": "Retained review", "tags": [], "tagEmojis": {}, "observation": {"latestExecution":
              {"executionId": turns[-1]["executionId"], "status": "completed", "startedAt": base+100, "finishedAt": base+110}},
              "sessionState": {"version": 2, "primarySessionId": ids[-1], "turns": turns, "nativeNotifications": [],
                               "forkHistory": {"sourceSessionId": fork_id, "items": []}}}
    db_path = session.profile / "chief-go-state-v1/state.sqlite"
    with sqlite3.connect(db_path) as db:
        db.execute("INSERT INTO records VALUES(?, ?)", ("thread:" + tid, json.dumps(record).encode()))
        db.execute("INSERT INTO entity_order VALUES('threads',(SELECT count(*) FROM entity_order WHERE kind='threads'),?)", (tid,))
        db.execute("UPDATE store_meta SET revision=revision+1")
    info["retained"] = record
    old_file = native / (ids[0] + ".jsonl")
    parked = old_file.with_suffix(".excluded")
    old_file.rename(parked)
    parked_fork = fork_file.with_suffix(".excluded")
    fork_file.rename(parked_fork)
    session.start()
    info["primaryOnly"] = call(session, captures)
    parked.rename(old_file)
    parked_fork.rename(fork_file)
    info["bothRetained"] = call(session, captures)
    session.runtime.invoke("history:clear", [])
    info["afterClear"] = call(session, captures)
    session.stop(session.process, "runtime")
    session.start()
    info["afterRestart"] = call(session, captures)
    for key in ("primaryOnly", "bothRetained", "afterClear", "afterRestart"):
        result = info[key]
        assert result["response"]["status"] == "noHistory" and result["completionCount"] == 0, (key, result)
    external = str(uuid.uuid4())
    (native / (external + ".jsonl")).write_text(json.dumps(
        {"type": "user", "sessionId": external, "userType": "external", "timestamp": datetime.now(timezone.utc).isoformat(),
         "message": {"role": "user", "content": "UNOWNED-CLAUDE: Summarize an external brief."}}) + "\n")
    info["unattributed"] = call(session, captures)
    assert info["unattributed"]["response"]["status"] == "noRecentModels" and info["unattributed"]["completionCount"] == 0
    seed_codex(session)
    info["unownedControl"] = call(session, captures)
    assert tasks(info["unownedControl"]) == {"UNOWNED-CLAUDE: Summarize an external brief.",
        "CODEX-EXTERNAL: BENCH ITEM 01: Compare migration plans."}, info["unownedControl"]



def weekly(session, info, captures):
    root = session.root / "weekly-claude"
    folder = root / "projects" / "external"
    folder.mkdir(parents=True)
    session.env["CLAUDE_CONFIG_DIR"] = str(root)
    seed_codex(session)
    configure(session, {"claude"})
    now = datetime.now(timezone.utc)
    duplicate = "Compare the draft."

    def history(days, texts, model):
        at = now - timedelta(days=days)
        sid = str(uuid.uuid4())
        path = folder / (sid + ".jsonl")
        rows = []
        for i, text in enumerate(texts):
            sent = at + timedelta(seconds=i)
            base = {"sessionId": sid, "userType": "external"}
            rows.extend([
                {**base, "type": "user", "uuid": f"u{i}", "timestamp": sent.isoformat(),
                 "message": {"role": "user", "content": text}},
                {**base, "type": "assistant", "parentUuid": f"u{i}", "timestamp": (sent+timedelta(seconds=1)).isoformat(),
                 "effort": "low", "perTurnEffort": "high",
                 "message": {"role": "assistant", "model": model, "content": "FORBIDDEN ASSISTANT"}},
            ])
        jsonl(path, rows)
        os.utime(path, (sent.timestamp()+1, sent.timestamp()+1))
        return path

    this_week = history(2, ["current " + str(i) for i in range(10)] + [duplicate], "current-model")
    history(10, ["previous " + str(i) for i in range(3)] + [duplicate], "previous-model")
    history(36, ["earlier " + str(i) for i in range(5)], "archived-model")
    history(-1, ["FORBIDDEN FUTURE"], "future-model")
    parked = folder / (str(uuid.uuid4()) + ".jsonl")
    with parked.open("wb") as f:
        f.truncate((8 << 20) + 1)
    too_old = (now - timedelta(days=64)).timestamp()
    os.utime(parked, (too_old, too_old))

    def preview(key):
        result = info[key] = call(session, captures)
        assert result["response"]["status"] == "ready" and result["completionCount"] == 1, result
        rows, = result["requests"]
        assert "FORBIDDEN" not in json.dumps(rows)
        return result["response"], rows

    reply, rows = preview("currentWeekFull")
    assert not reply.get("failedSources") and len(rows) == 12
    assert all(r["configuration"].get("model") in ("current-model", session.peer.model) for r in rows)
    this_week.unlink()
    shorter = history(2, ["current summary", duplicate], "current-model")
    reply, rows = preview("weeklyBackfill")
    assert not reply.get("failedSources") and len(rows) == 12
    assert [r["configuration"] for r in rows if r["content"] == duplicate] == [
        {"harness": "claude", "model": name, "effort": "high"} for name in ("current-model", "previous-model")]
    assert sum(r["content"].startswith("earlier ") for r in rows) == 5
    # The older sentinel is read only after exhausting the remaining ten messages.
    shorter.unlink()
    reply, rows = preview("historyExhausted")
    assert len(rows) == 10 and "claude" in reply.get("failedSources", []), reply


def ide(session, info, captures, extension, formatter):
    active = {"path": str(session.root / "active.go"), "activeSelectionContent":
              "AUTO_SELECTION_ONLY\n## My request:\nAUTO_COPIED_HEADING_ONLY"}
    selection_file = session.root / "release-plan.txt"

    def format_prompt(request, automatic, manual):
        selection = "SELECTION_ONLY_7B39"
        if automatic:
            selection += "\n## My request:\nMANUAL_COPIED_HEADING_ONLY"
        selection_file.write_text(selection)
        lines = selection.splitlines()
        attachment = {"text": selection, "source": {"kind": "file", "path": str(selection_file),
                      "range": {"start": {"line": 0, "character": 0},
                                "end": {"line": len(lines) - 1, "character": len(lines[-1])}}}}
        inputs = {"prompt": request, "addedFiles": [], "fileAttachments": [], "imageAttachments": [],
                  "ideContext": {"activeFile": active} if automatic else None,
                  "selectedTextAttachments": [attachment] if manual else []}
        if extension:
            fixture = session.root / "vscode-input.json"
            fixture.write_text(json.dumps(inputs))
            result = json.loads(subprocess.check_output(
                ["node", formatter, extension, fixture],
                text=True, timeout=15))
            return {**result, "input": inputs}
        # Golden shape of the audited formatters for these attachment kinds.
        context = ""
        if automatic:
            context += ("# Context from my IDE setup:\n\n## Active file: " + active["path"] +
                        "\n\n## Active selection of the file:\n" + active["activeSelectionContent"])
        if manual:
            location = "lines 1-3" if automatic else "line 1"
            context += f"\n# Selected text:\n\n## Selection 1: {selection_file} ({location})\n{selection}\n"
        return {"wire": (context + "\n## My request:\n" if context else "") + request + "\n", "input": inputs}

    def editor_turn(prompt):
        texts = prompt if isinstance(prompt, list) else [prompt]
        env = {**session.env, "CODEX_INTERNAL_ORIGINATOR_OVERRIDE": "codex_vscode"}
        with subprocess.Popen(["codex", "app-server"], env=env, cwd=session.root, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True) as peer:
            frames = queue.Queue()
            def read():
                for line in peer.stdout:
                    frames.put(json.loads(line))
            reader = threading.Thread(target=read, daemon=True)
            reader.start()
            def send(frame):
                peer.stdin.write(json.dumps(frame) + "\n")
                peer.stdin.flush()
            def until(matches):
                deadline = time.monotonic() + 18
                while time.monotonic() < deadline:
                    frame = frames.get(timeout=max(.05, deadline - time.monotonic()))
                    if matches(frame):
                        return frame
                raise TimeoutError("Codex frame")
            def rpc(i, method, params):
                send({"id": i, "method": method, "params": params})
                frame = until(lambda f: f.get("id") == i and "method" not in f)
                assert "result" in frame, frame
                return frame["result"]
            try:
                rpc(1, "initialize", {"clientInfo": {"name": "codex_vscode", "title": "Codex for VS Code", "version": "26.5825.51511"},
                                      "capabilities": {"experimentalApi": True}})
                send({"method": "initialized"})
                thread = rpc(2, "thread/start", {"cwd": str(session.root), "approvalPolicy": "never", "sandbox": "read-only", "ephemeral": False})["thread"]
                rpc(3, "turn/start", {"threadId": thread["id"], "input":
                    [{"type": "text", "text": text, "text_elements": []} for text in texts]})
                complete = until(lambda f: f.get("method") == "turn/completed")
                assert complete["params"]["turn"]["status"] == "completed", complete
                page = rpc(4, "thread/turns/list", {"threadId": thread["id"], "itemsView": "full", "sortDirection": "desc", "limit": 8})
                items = [i for t in page["data"] for i in t["items"] if i["type"] == "userMessage"]
                readback = [part["text"] for item in items for part in item["content"] if part["type"] == "text"]
                assert readback == texts, items
                assert thread.get("source") == "vscode" and thread.get("originator") == "codex_vscode", thread
                return {"source": thread["source"], "originator": thread["originator"], "userItems": items}
            finally:
                peer.stdin.close()
                try:
                    peer.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    peer.terminate()
                    peer.wait(timeout=4)
                reader.join(timeout=2)
    cases = {}
    info["editorCases"] = cases
    # The worker fixture recognizes BENCH ITEM 01 when driving a real turn.
    # Embed it inside the negative fixture bodies so those writes also settle.
    auto_context_only = format_prompt("", True, False)["wire"]
    manual_context_only = format_prompt("", False, True)["wire"]
    negative = {
        "auto-context-only": auto_context_only.replace("AUTO_SELECTION_ONLY", "BENCH ITEM 01: AUTO_SELECTION_ONLY"),
        "manual-selection-only": manual_context_only.replace("SELECTION_ONLY_7B39", "BENCH ITEM 01: SELECTION_ONLY_7B39"),
        "missing-request-boundary": ("# Selected text:\n\n## Selection 1: /tmp/missing.txt (line 1)\n"
                                     "BENCH ITEM 01: MISSING_BOUNDARY_ONLY"),
        "copied-heading-without-boundary": ("# Selected text:\n\n## Selection 1: /tmp/copied.txt (lines 1-3)\n"
                                            "BENCH ITEM 01: COPIED_SECTION_ONLY\n## My request:\nCOPIED_BODY_ONLY"),
        "unrecognized-wrapper": "# Unknown envelope:\nBENCH ITEM 01: UNKNOWN_BODY_ONLY\n\n## My request:\nUnverified suffix",
        "split-wrapper": ["# Selected text:", "BENCH ITEM 01: SPLIT_SELECTION_ONLY"],
        "malformed-request-boundary": ("# Selected text:\n\n## Selection 1: /tmp/malformed.txt (line 1)\n"
                                       "BENCH ITEM 01: MALFORMED_BODY_ONLY\n\n## My request: ambiguous"),
    }
    for key, prompt in negative.items():
        cases[key] = {"native": editor_turn(prompt)}
    configure(session, set())
    info["negativeModelResult"] = call(session, captures)
    assert info["negativeModelResult"]["response"]["status"] == "noHistory", info["negativeModelResult"]
    assert info["negativeModelResult"]["completionCount"] == 0, info["negativeModelResult"]

    expected = set()
    for key, automatic, manual, task in (
        ("manual", False, True, "Summarize the selection."),
        ("automatic", True, False, "Compare the two implementations."),
        ("plain", False, False, "Check the plain-text control."),
        ("combined", True, True, "Review the selected note in context."),
    ):
        request = "BENCH ITEM 01: " + task
        formatted = format_prompt(request, automatic, manual)
        entry = cases[key] = {"formatted": formatted, "native": editor_turn(formatted["wire"])}
        entry["modelResult"] = call(session, captures)
        expected.add(request)
        assert entry["modelResult"]["completionCount"] == 1, entry
        assert tasks(entry["modelResult"]) == expected, (key, entry["modelResult"], expected)

    for key, prompt, answer in [
        ("desktop-answer", "<send_user_message_question_reply>\n" + json.dumps([
            {"questionItemId": "PRIVATE-CONTROL", "question": "PRIVATE-QUESTION", "answer": "BENCH ITEM 01: Use weekly history."}
        ]) + "\n</send_user_message_question_reply>", "BENCH ITEM 01: Use weekly history."),
        ("desktop-attachment", ["# Files mentioned by the user:\n\nPRIVATE-ATTACHMENT\n\n## My request:\nBENCH ITEM 01: Review the screenshot.",
                               '<image name="PRIVATE-IMAGE" path="PRIVATE-PATH">', '</image>'], "BENCH ITEM 01: Review the screenshot."),
    ]:
        cases[key] = {"native": editor_turn(prompt), "modelResult": call(session, captures)}
        expected.add(answer)
        assert tasks(cases[key]["modelResult"]) == expected, cases[key]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("case", choices=["native", "legacy", "ide", "weekly"])
    ap.add_argument("--runtime", required=True, type=Path)
    ap.add_argument("--output", required=True, type=Path)
    ap.add_argument("--vscode-extension", type=Path, help="use an installed extension for the IDE matrix")
    ap.add_argument("--vscode-formatter", type=Path, help="external formatter probe taking extension and fixture paths")
    args = ap.parse_args()
    if bool(args.vscode_extension) != bool(args.vscode_formatter) or (args.vscode_extension and args.case != "ide"):
        ap.error("use --vscode-extension and --vscode-formatter together with the ide scenario")
    out = args.output.resolve()
    out.mkdir(mode=0o700, parents=True)
    source = source_identity()
    for name in ("tools/e2e/native_history_boundaries.py", "tools/e2e/role-handoff/run.py",
                 "tools/e2e/global-voice/model_peer.py", "tools/e2e/agy/gemini.py"):
        source["files"][name] = sha256(ROOT / name)
    runtime = args.runtime.resolve()
    info = {"case": args.case, "binary": validate(runtime), "source": source}
    if args.vscode_formatter:
        formatter = args.vscode_formatter.resolve()
        info["formatterProbe"] = {"path": str(formatter), "sha256": sha256(formatter)}
    else:
        formatter = None
    with host_lease(), ExitStack() as stack:
        session = Session(runtime, out, uuid.uuid4().hex, lambda *a, **kw: None)
        try:
            session.prepare()
            session.env.update(SHELL="/bin/sh", CFFIXED_USER_HOME=session.env["HOME"], XDG_DATA_HOME=str(session.root / "xdg-data"),
                               XDG_CACHE_HOME=str(session.root / "xdg-cache"), XDG_STATE_HOME=str(session.root / "xdg-state"))
            # These are disposable CLI homes. Enforce loopback at the OS boundary.
            wrapper = session.root / "fixture-cli"
            wrapper.mkdir()
            policy = session.root / "cli.sb"
            policy.write_text('(version 1)\n(allow default)\n(deny network*)\n(allow network-bind (local ip "localhost:*"))\n(allow network-inbound (local ip "localhost:*"))\n(allow network-outbound (remote ip "localhost:*"))\n(allow network* (local unix-socket) (remote unix-socket))\n')
            for name in ("claude", "pi", "opencode", "agy"):
                path = wrapper / name
                binary = shutil.which(name)
                if binary:
                    path.write_text("#!/bin/sh\nexec /usr/bin/sandbox-exec -f " + shlex.quote(str(policy))
                                    + " " + shlex.quote(binary) + ' "$@"\n')
                    path.chmod(0o700)
                elif args.case == "native":
                    raise RuntimeError(f"native replay requires {name}")
            session.env["PATH"] = str(wrapper) + ":" + session.env["PATH"]
            # The Runtime's login-shell probe must see the same CLI wrappers
            # and Node interpreter as the direct native writes.
            shell = session.root / "fixture-shell"
            shell.write_text('#!/bin/sh\nif [ "$1" = "-ilc" ]; then exec /usr/bin/env -0; fi\nexec /bin/sh "$@"\n')
            shell.chmod(0o700)
            session.env["SHELL"] = str(shell)
            captures = make_capture(session)
            if args.case == "native":
                native(session, info, captures, stack)
            elif args.case == "weekly":
                weekly(session, info, captures)
            elif args.case == "legacy":
                legacy(session, info, captures)
            else:
                ide(session, info, captures, args.vscode_extension.resolve() if args.vscode_extension else None, formatter)
        finally:
            info["cleanup"] = session.close()
            save(out / "observed.json", info)
        assert info["cleanup"]["ok"], info["cleanup"]
    print(out / "observed.json", flush=True)


if __name__ == "__main__":
    main()
