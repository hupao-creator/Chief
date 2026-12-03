"""Replay on-demand Antigravity quota through a Chief message and a saved Talk."""
import argparse
from datetime import datetime
import json
from pathlib import Path
import shutil
import sys
import uuid

TOOLS = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(TOOLS / "e2e"), str(TOOLS / "benchmarks")]
from adapter import wait_for
from build import validate
from gate.runner import lease
from lifecycle import Session
from provider import declared_tools, find_tool
from reading.public import content
from report import save


RESET = "2027-01-03T14:30:00Z"
PRIVATE_ERROR = "private-fixture-diagnostic"


def install_agy(root):
    directory = root / "bin"
    directory.mkdir()
    executable = directory / "agy"
    executable.write_text(f"#!{sys.executable}\n" + """
import json, os, sys
from pathlib import Path
directory = Path(__file__).parent
args = sys.argv[1:]
if args == ["acp", "--stdio"]:
    sys.exit(1)
with (directory / "calls.jsonl").open("a") as calls:
    print(json.dumps([args, os.environ.get("AGY_CLI_DISABLE_AUTO_UPDATE")]), file=calls)
case = json.loads((directory / "fixture.json").read_text())
if args == ["--version"]:
    print(case["version"])
elif args == ["usage", "--json"]:
    print(json.dumps(case["envelope"]))
    sys.exit(case["exit"])
else:
    sys.exit(2)
""")
    executable.chmod(0o700)
    for name in ("codex", "node"):
        path = shutil.which(name)
        if path:
            (directory / name).symlink_to(path)
    return directory


def usage_case(version, groups=(), error=False):
    envelope = {"status": "SUCCESS", "command": {"name": "usage", "data": {"groups": groups}}}
    if error:
        envelope = {"status": "ERROR", "error": PRIVATE_ERROR}
    return {"version": version, "envelope": envelope, "exit": int(error)}


def tool_output(item):
    value = json.loads(item["output"].split("\nOutput:\n")[-1])
    if "content" in value:
        value = json.loads(next(part["text"] for part in value["content"] if part["type"] == "text"))
    return value


def run_case(session, directory, name, question, fixture, expected, expected_commands):
    save(directory / "fixture.json", fixture)
    peer = session.peer
    runtime = session.runtime
    original = peer.respond
    result = {}
    call_id = "agy_" + name
    talk_id = "talk_" + name

    def respond(request):
        declarations = declared_tools(request)
        talk = find_tool(declarations, "talk")
        if not talk:
            return original(request)
        peer.request_count += 1
        outputs = {item["call_id"]: item for item in request["input"] if item.get("type") == "function_call_output"}
        if talk_id in outputs:
            return peer.response_events("Done.", None)
        if call_id in outputs:
            reading = tool_output(outputs[call_id])
            result["reading"] = reading
            if reading["availability"] == "available":
                lines = [f"{w['group']} {w['window']}: {w['remainingPercent']}% ({w.get('resetsAt', 'no reset')})"
                         for w in reading["windows"]]
                reply = " | ".join(lines)
            else:
                reply = "Usage unavailable. " + reading["note"]
            tool, ident, args = talk, talk_id, {"text": reply}
        elif name == "greeting":
            tool, ident, args = talk, talk_id, {"text": "Hello."}
        else:
            tool = find_tool(declarations, "read_account_usage")
            if not tool:
                raise ValueError("Chief did not advertise read_account_usage")
            ident, args = call_id, {"harnessId": "agy"}
        return peer.response_events("", {"type": "function_call", "name": tool[0], "namespace": tool[1],
                                          "call_id": ident, "arguments": json.dumps(args)})

    peer.respond = respond
    try:
        def owner():
            return next((t for t in runtime.state()["threads"] if t.get("moku")), {})
        before = (owner().get("observation", {}).get("latestExecution") or {}).get("executionId")
        runtime.invoke("moku:submit", [{"input": {"parts": [{"kind": "text", "text": question}]}}])

        def completed(thread):
            if peer.failures:
                raise RuntimeError(str(peer.failures))
            turn = thread.get("observation", {}).get("latestExecution") or {}
            if turn.get("executionId") == before:
                return False
            if turn.get("status") in ("interrupted", "failed"):
                raise RuntimeError(f"{name}: Chief {turn}")
            return turn.get("status") == "completed"
        thread = wait_for(owner, completed, 45)
    finally:
        peer.respond = original
    messages = content(runtime, thread["id"], {"kind": "moku-conversation"})["value"]["messages"]
    if (len(messages) < 2 or messages[-2]["role"] != "user" or messages[-2]["text"] != question
            or messages[-1]["role"] != "chief"):
        raise AssertionError(f"{name}: missing question or Chief reply in conversation")
    reply = messages[-1]["text"]
    if isinstance(expected, str):
        if expected not in reply:
            raise AssertionError(f"{name}: unexpected reply: {reply}")
    elif sorted(reply.split(" | ")) != sorted(expected):
        raise AssertionError(f"{name}: wrong public quota reply: {reply}")
    if name != "greeting":
        reading = result["reading"]
        datetime.fromisoformat(reading["observedAt"].replace("Z", "+00:00"))
        if (reading["source"] != "Antigravity CLI usage" or PRIVATE_ERROR in json.dumps(reading)
                or reading["availability"] != ("unknown" if isinstance(expected, str) else "available")
                or (isinstance(expected, str) and reading["windows"])):
            raise AssertionError(f"{name}: invalid account reading: {reading}")
    log = directory / "calls.jsonl"
    calls = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
    if calls != [[args, "true"] for args in expected_commands]:
        raise AssertionError(f"{name}: unexpected AGY calls {calls}")
    log.unlink(missing_ok=True)
    save(session.output / (name + ".json"), {"question": question, "reply": reply, "calls": calls, **result})


def main(binary, output):
    output.mkdir(parents=True, exist_ok=False)
    save(output / "runtime.json", validate(binary))
    def event(kind, **fields):
        with (output / "events.jsonl").open("a") as stream:
            print(json.dumps({"event": kind, **fields}), file=stream)
    session = Session(binary, output, uuid.uuid4().hex, event)
    try:
        session.prepare()
        directory = install_agy(session.root)
        session.env.update(PATH=str(directory) + ":/usr/bin:/bin", SHELL="/usr/bin/false")
        save(directory / "fixture.json", usage_case("1.5.22", error=True))
        session.start()
        session.configure()  # Codex is both Chief and its sole dispatch target.
        version, usage = ["--version"], ["usage", "--json"]
        run_case(session, directory, "greeting", "Say hello.", usage_case("1.5.22"), "Hello.", [])
        gemini = {"name": "Gemini", "buckets": [
            {"name": "Five hours", "id": "gemini-5h", "window": "5h", "remaining_fraction": 0.55125, "reset_time": RESET},
            {"name": "Weekly", "id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0},
            {"name": "Daily", "id": "gemini-daily", "window": "daily"}]}
        disabled = {"name": "Unmetered", "buckets": [
            {"name": "Weekly", "id": "disabled", "window": "weekly", "remaining_fraction": 1, "disabled": True}]}
        run_case(session, directory, "first", "How much Antigravity quota remains and when does it reset?",
                 usage_case("1.5.22", [gemini, disabled]),
                 [f"Gemini 5h: 55.13% ({RESET})", "Gemini weekly: 0% (no reset)"], [version, usage])
        other = {"name": "Partner", "buckets": [
            {"name": "Burst", "id": "partner-burst", "window": "burst", "remaining_fraction": 1}]}
        run_case(session, directory, "switched", "I switched Antigravity accounts. Check my quota again.",
                 usage_case("1.5.22", [other]), ["Partner burst: 100% (no reset)"], [version, usage])
        run_case(session, directory, "failed", "Read my Antigravity quota now.",
                 usage_case("1.5.22", error=True), "Usage unavailable.", [version, usage])
        run_case(session, directory, "older", "Can this Antigravity installation show my quota?",
                 usage_case("1.5.20"), "1.5.22", [version])
    finally:
        cleanup = session.close()
        save(output / "cleanup.json", cleanup)
        if not cleanup["ok"]:
            raise RuntimeError(f"Replay cleanup: {cleanup['errors']}")
    print(f"Antigravity account usage replay passed. Evidence: {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    with lease():
        main(args.runtime.resolve(), args.output.resolve())
