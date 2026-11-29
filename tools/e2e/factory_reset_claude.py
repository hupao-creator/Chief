"""Hold a Claude stdio turn until the production Runtime closes its process."""
import json
import os
from pathlib import Path
import sys

if "--version" in sys.argv:
    print("2.1.0 (Claude Code)")
    sys.exit(0)

for line in sys.stdin:
    frame = json.loads(line)
    if frame["type"] == "user":
        if "Keep this task running" in json.dumps(frame["message"]["content"]):
            (Path.home() / "running-peer").write_text(str(os.getpid()))
        continue
    if frame["type"] == "control_request":
        kind = frame["request"]["subtype"]
        value = {"models": [{"value": "fixture-model", "supportsEffort": False}]} if kind == "initialize" else {}
        if kind == "get_settings":
            value = {"applied": {"model": "fixture-model"}}
        print(json.dumps({"type": "control_response", "response": {"subtype": "success",
              "request_id": frame["request_id"], "response": value}}), flush=True)
