#!/usr/bin/env python3
"""Settle the previous user message while a follow-up waits for settings."""
import json
import os
from pathlib import Path
import sys
import time


def emit(frame):
    print(json.dumps(frame), flush=True)


previous = None
for line in sys.stdin:
    frame = json.loads(line)
    if frame["type"] == "user":
        previous = frame["uuid"]
        emit(frame)
        if log := os.environ.get("PEER_COMPLETED_INPUTS"):
            content = frame["message"]["content"]
            texts = [content] if isinstance(content, str) else [part.get("text", "") for part in content]
            prompts = [text for text in texts if text.startswith(("commit-", "/goal commit-"))]
            session = next(arg.split("=", 1)[0] for arg in sys.argv
                           if arg.startswith(("--session-id=", "--resume=")))
            with Path(log).open("a") as writes:
                # Record every user frame, including one missing its intended prompt.
                print(session, *prompts, sep="\t", file=writes)
            emit({"type": "result", "user_message_uuid": previous, "subtype": "success", "result": "Done"})
            previous = None
    elif frame["type"] == "control_request":
        response = {}
        kind = frame["request"]["subtype"]
        if kind == "initialize":
            response = {"models": [{"value": "fixture", "supportedEffortLevels": ["medium"]}]}
        elif kind == "get_settings":
            response = {"applied": {"model": "fixture", "effort": "medium"}}
            if previous is not None and not (Path.home() / "settled").exists():
                reason = os.environ["PEER_ERROR"]
                field = os.environ["PEER_ERROR_FIELD"]
                emit({"type": "result", "user_message_uuid": previous, "is_error": True,
                      field: [reason] if field == "errors" else reason})
                previous = None
                while not (Path.home() / "settled").exists():
                    time.sleep(0.005)
        emit({"type": "control_response", "response": {"subtype": "success",
              "request_id": frame["request_id"], "response": response}})
