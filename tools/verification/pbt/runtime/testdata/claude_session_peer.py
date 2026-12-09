#!/usr/bin/env python3
"""Record launches and enforce a refusal scoped to one native transcript."""
import json
import os
from pathlib import Path
import sys

root = Path.home()
flags = [arg for arg in sys.argv if arg.startswith(("--resume=", "--session-id=", "--fork-session", "--resume-session-at="))]
session = next(arg.split("=", 1)[1] for arg in reversed(flags) if arg.startswith(("--resume=", "--session-id=")))
scenario = os.environ["PEER_SESSION_SCENARIO"]
launches = root / "launches"
initial = not launches.exists()
with launches.open("a") as log:
    print(json.dumps(flags), file=log)
if initial and scenario == "startup":
    sys.exit("fixture exits before system:init")


def emit(frame):
    print(json.dumps(frame), flush=True)


for line in sys.stdin:
    frame = json.loads(line)
    if frame["type"] == "control_request":
        kind = frame["request"]["subtype"]
        reply = {"applied": {"model": "fixture", "effort": "medium"}} if kind == "get_settings" else {}
        emit({"type": "control_response", "response": {"request_id": frame["request_id"], "subtype": "success", "response": reply}})
    elif frame["type"] == "user":
        content = frame["message"]["content"]
        with (root / "inputs").open("a") as log:
            print(json.dumps([session, content]), file=log)
        first = content == "first"
        if first and scenario in ("wire-lost", "confirmed-exit"):
            if scenario == "confirmed-exit":
                emit({"type": "system", "subtype": "init", "session_id": session})
            sys.exit("fixture exited after reading input")
        notice = os.environ.get("PEER_REFUSAL_NOTICE", "none") if first else "none"
        refusal = {"type": "system", "subtype": "model_refusal_no_fallback",
                   "session_id": session, "refused_user_message_uuid": frame["uuid"]}
        if notice == "before-echo":
            emit(refusal)
        emit(frame)
        if notice == "foreign-session":
            emit(dict(refusal, session_id="other-session"))
        elif notice == "foreign-input":
            emit(dict(refusal, refused_user_message_uuid="other-input"))
        result = {"type": "result", "session_id": session, "subtype": "success", "user_message_uuid": frame["uuid"]}
        emit(dict(result, user_message_uuid="foreign", stop_reason="refusal", is_error=True))
        if first and scenario in ("refusal", "fallback", "no-fallback"):
            projects = root / ".claude" / "projects" / "fixture"
            projects.mkdir(parents=True, exist_ok=True)
            (projects / (session + ".jsonl")).write_text(json.dumps({
                "type": "assistant", "uuid": "native-checkpoint", "sessionId": session, "message": {"id": "msg_first"}}) + "\n")
            emit({"type": "assistant", "message": {"id": "msg_first", "stop_reason": "refusal",
                  "content": [{"type": "text", "text": "Fixture refusal"}]}})
            subtype = "model_refusal_no_fallback" if scenario != "fallback" else "model_refusal_fallback"
            emit({"type": "system", "subtype": subtype, "session_id": session, "refused_user_message_uuid": frame["uuid"]})
        if first and scenario in ("refusal", "no-fallback"):
            (root / ("refused-" + session)).touch()
        if (root / ("refused-" + session)).exists():
            if scenario != "no-fallback":
                result["stop_reason"] = "refusal"
            emit(dict(result, is_error=True, result="fixture provider refusal"))
        elif content == "read-only-question" and "--restricted" in sys.argv:
            emit(dict(result, stop_reason="refusal", is_error=True, result="fixture read refusal"))
        elif first and scenario == "ordinary-error":
            emit(dict(result, is_error=True, result="fixture provider refusal"))
        else:
            emit(dict(result, stop_reason="end_turn", result="Done"))
