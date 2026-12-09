#!/usr/bin/env python3
"""ACP peer that finishes the cancelled prompt once all permissions have replies."""

import json
import sys
from pathlib import Path


def emit(**frame):
    print(json.dumps({"jsonrpc": "2.0", **frame}), flush=True)


script = json.loads(Path("frames.json").read_text())
pending = {frame["id"] for frame in script if "id" in frame}
race_answer = 99 in pending
stopping = False
finished = False
with Path("received.jsonl").open("w", buffering=1) as received:
    for line in sys.stdin:
        frame = json.loads(line)
        method = frame.get("method")
        if method == "initialize":
            emit(id=frame["id"], result={"protocolVersion": 1, "agentInfo": {
                "name": "Antigravity ACP Server", "version": "1.5.22"}})
        elif method == "session/new":
            emit(id=frame["id"], result={"sessionId": "sess", "modes": {"currentModeId": "default"}})
        elif method == "session/prompt":
            prompt = frame["id"]
            for event in script:
                emit(**event)
        elif method == "session/cancel":
            received.write(line)
            if race_answer and not stopping:
                pending.add(999)
                emit(id=999, method="session/request_permission", params={
                    "sessionId": "sess", "toolCall": {"toolCallId": "late", "title": "Late"},
                    "options": [{"optionId": "no", "kind": "reject_once", "name": "Decline"}]})
            stopping = True
        elif method is None:
            received.write(line)
            pending.discard(frame["id"])
        else:
            raise ValueError(method)
        if stopping and not pending and not finished:
            emit(id=prompt, result={"stopReason": "cancelled"})
            finished = True
