#!/usr/bin/env python3
"""External deterministic Claude Code stdio peer for admission and usage."""
import json
import os
import sys


def emit(frame):
    print(json.dumps(frame), flush=True)


if os.environ["PEER_MODE"] == "exit-before-read":
    print("failed to load profile", file=sys.stderr, flush=True)
    sys.exit(23)

previous = None
for line in sys.stdin:
    frame = json.loads(line)
    if frame["type"] == "control_request":
        response = {}
        if frame["request"]["subtype"] == "initialize":
            mode = os.environ["PEER_MODE"]
            if mode == "refusal":
                emit({"type": "result", "is_error": True, "errors": ["provider rejected resumed session"]})
                continue
            if mode == "exit":
                print("failed to load profile", file=sys.stderr, flush=True)
                sys.exit(23)
            emit({"type": "result", "subtype": "success", "result": ""})
            emit({"type": "system", "subtype": "init", "claude_code_version": os.environ.get("PEER_VERSION", "2.1.300")})
            response = {"models": [{"value": "fixture", "supportsEffort": False}]}
        elif frame["request"]["subtype"] == "get_settings":
            response = {"applied": {"model": "fixture"}}
        emit({"type": "control_response", "response": {"request_id": frame["request_id"],
              "subtype": "success", "response": response}})
    elif frame["type"] == "user":
        if previous:
            emit(previous)
        emit(frame)
        amounts = json.loads(frame["message"]["content"])
        deltas = amounts.pop("delta", None)
        previous = {"type": "result", "user_message_uuid": frame["uuid"], "subtype": "success",
              "modelUsage": {model: {"costUSD": amount} for model, amount in amounts.items()},
              "result": "done"}
        if deltas is not None:
            previous["model_usage_since_last_result"] = {model: {"costUSD": cost} for model, cost in deltas.items()}
        emit(previous)
