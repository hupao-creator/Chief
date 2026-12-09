#!/usr/bin/env python3
"""Pi state can switch after prompt admission and flush new JSONL on stdin EOF."""

import json
import sys
from pathlib import Path

if "--version" in sys.argv:
    print("1.5.2")
    sys.exit()

plan = json.loads(Path("plan.json").read_text())
path = Path("initial.jsonl")
active = False
for line in sys.stdin:
    cmd = json.loads(line)
    kind = cmd["type"]
    if kind == "get_state":
        data = {"model": {"id": "fixture", "provider": "fixture"}, "thinkingLevel": "off",
                "sessionFile": str(path.resolve() if plan["absolute"] else path)}
    elif kind == "get_available_thinking_levels":
        data = {"levels": ["off"]}
    elif kind == "prompt":
        active = True
        path = Path(plan["path"])
        data = {"disposition": "started"}
    else:
        raise ValueError(kind)
    print(json.dumps({"type": "response", "id": cmd["id"], "command": kind,
                      "success": True, "data": data}), flush=True)

if active and plan["write"]:
    path.write_text(plan["jsonl"])
