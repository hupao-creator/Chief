"""Scripted ACP peer that exits without replying to a prompt."""
import json
import sqlite3
import sys
from pathlib import Path

if sys.argv[1:] == ["--version"]:
    print("1.5.22-fixture")
    sys.exit(0)

session_id = "exit-replay"
model = "gemini-fixture"
for line in sys.stdin:
    request = json.loads(line)
    method = request["method"]
    if method == "initialize":
        result = {"protocolVersion": 1, "agentInfo": {"name": "Antigravity ACP Server", "version": "1.5.22"},
                  "agentCapabilities": {"sessionCapabilities": {"resume": {}}}}
    elif method in ("session/new", "session/resume"):
        if method == "session/resume":
            assert request["params"]["sessionId"] == session_id
        result = {"sessionId": session_id, "models": {"currentModelId": "default",
                  "availableModels": [{"modelId": model, "name": model}]}, "modes": {"currentModeId": "default"}}
    elif method == "session/set_model":
        result = {}
    elif method == "session/prompt":
        assert request["params"]["sessionId"] == session_id
        directory = Path.home() / ".gemini" / "antigravity-cli" / "conversations"
        directory.mkdir(parents=True, exist_ok=True)
        if not any(p.get("text") == "Exit with no new provider error." for p in request["params"]["prompt"]):
            with sqlite3.connect(directory / (session_id + ".db")) as db:
                db.execute("CREATE TABLE steps(idx INTEGER, step_type INTEGER)")
                db.execute("INSERT INTO steps VALUES (1, 17)")
        print("private-fixture-stderr", file=sys.stderr)
        sys.exit(2)
    else:
        raise ValueError(method)
    print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
