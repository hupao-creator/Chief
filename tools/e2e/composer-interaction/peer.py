"""Claude stdio peer for the fieldless elicitation. Log the response actually received."""
import json
from pathlib import Path
import sys

def emit(value):
    print(json.dumps(value), flush=True)

if "--version" in sys.argv:
    print("2.1.0 (Claude Code)")
    sys.exit(0)

pending = {}
for line in sys.stdin:
    frame = json.loads(line)
    kind = frame["type"]
    if kind == "control_request":
        subtype = frame["request"]["subtype"]
        value = {}
        if subtype == "initialize":
            value = {"models": [{"value": "fixture-model", "supportsEffort": False}]}
        if subtype == "get_settings":
            value = {"applied": {"model": "fixture-model"}}
        emit({"type": "control_response", "response": {"subtype": "success", "request_id": frame["request_id"], "response": value}})
    elif kind == "user":
        emit(frame)
        message = json.dumps(frame["message"]["content"])
        if "Composer replay " in message:
            request_id = "fixture-" + frame["uuid"]
            pending[request_id] = frame["uuid"]
            if "Composer replay url" in message:
                request = {"subtype": "elicitation", "mode": "url", "title": "Confirm in browser", "url": "https://example.invalid/confirm"}
            elif "Composer replay question" in message:
                request = {"subtype": "can_use_tool", "tool_name": "AskUserQuestion", "tool_use_id": "fixture-question",
                           "input": {"questions": [{"question": "Choose one", "options": [{"label": "First option"}]}]}}
            else:
                request = {"subtype": "can_use_tool", "tool_name": "Read", "tool_use_id": "fixture-permission", "input": {"path": "/fixture/note"}}
            emit({"type": "control_request", "request_id": request_id, "request": request})
        else:
            emit({"type": "result", "subtype": "success", "user_message_uuid": frame["uuid"], "result": "Done"})
    elif kind == "control_response" and frame["response"]["request_id"] in pending:
        response = frame["response"]
        with (Path.home() / "native-responses.jsonl").open("a") as log:
            print(json.dumps(response), file=log)
        emit({"type": "result", "subtype": "success", "user_message_uuid": pending.pop(response["request_id"]), "result": "Closed"})
