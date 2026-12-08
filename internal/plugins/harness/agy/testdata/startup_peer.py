#!/usr/bin/env python3
"""Reply to ACP lifecycle calls in an isolated native-summary property."""
import json
import os
import sys
from pathlib import Path

with (Path.home() / "launches").open("a") as log:
    print(os.getpid(), file=log)
for line in sys.stdin:
    frame = json.loads(line)
    if frame["method"] == "initialize":
        result = {"protocolVersion": 1, "agentInfo": {"name": "Antigravity ACP Server", "version": "1.5.20"}}
    elif frame["method"] == "session/new":
        result = {"sessionId": "fixture", "modes": {"currentModeId": "default"}}
    elif frame["method"] == "session/prompt":
        result = {"stopReason": "end_turn"}
    else:
        raise ValueError(frame["method"])
    print(json.dumps({"id": frame["id"], "jsonrpc": "2.0", "result": result}), flush=True)
