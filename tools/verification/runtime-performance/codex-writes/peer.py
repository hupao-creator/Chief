"""Bounded stdio peer for one Codex turn and its read-only discovery calls."""
import json
import os
from pathlib import Path
import sys
import time

PREFIX = "prefix" * 4096
PAIRS = 32
OUTPUT = "fixture\x00completed"
COMMAND = {"id": "command", "type": "commandExecution", "command": "fixture"}
TOOL = {"id": "tool", "type": "mcpToolCall", "server": "fixture", "tool": "example"}
MODEL = "fixture-model"


def emit(frame):
    print(json.dumps(frame), flush=True)


def notify(method, **params):
    emit({"method": method, "params": {"threadId": "fixture", "turnId": "turn", **params}})


def wait(name):
    path = Path(os.environ["HOME"]) / name
    deadline = time.monotonic() + 30
    while not path.exists():
        if time.monotonic() >= deadline:
            raise TimeoutError(name)
        time.sleep(.01)


def turn():
    wait("admitted")
    notify("item/started", item=TOOL)
    notify("item/started", item=COMMAND)
    # Five consecutive retries end a turn. Each progress kind must break the
    # sequence without requiring a subsequent assistant or completion frame.
    for progress in ("item/mcpToolCall/progress", "item/commandExecution/outputDelta", None):
        for _ in range(4):
            notify("error", willRetry=True, error={"message": "fixture transport retry"})
        if progress:
            notify(progress, **({"itemId": "tool", "message": "working"} if progress.endswith("progress")
                                else {"itemId": "command", "delta": "running"}))
    notify("item/agentMessage/delta", itemId="answer", delta=PREFIX)
    wait("burst")
    for _ in range(PAIRS):
        notify("item/commandExecution/outputDelta", itemId="command", delta="line\n")
        time.sleep(.002)
        notify("item/mcpToolCall/progress", itemId="tool", message="working")
        time.sleep(.002)
    notify("item/completed", item={**COMMAND, "exitCode": 0, "aggregatedOutput": OUTPUT})
    wait("finish")
    notify("item/completed", item={**TOOL, "status": "completed", "result": {"content": []}})
    answer = {"id": "answer", "type": "agentMessage", "text": PREFIX + "done"}
    notify("item/completed", item=answer)
    notify("turn/completed", turn={"id": "turn", "status": "completed", "items": [answer]})


def main():
    args = sys.argv[1:]
    if "--version" in args:
        print("codex-cli 0.171.0")
        return
    if args[:2] == ["debug", "models"]:
        emit({"models": [{"slug": MODEL, "default_reasoning_level": "medium",
                          "supported_reasoning_levels": [{"effort": "medium"}]}]})
        return
    for line in sys.stdin:
        frame = json.loads(line)
        if "id" not in frame:
            continue
        method, p = frame["method"], frame.get("params") or {}
        result = {"initialize": {"userAgent": "codex/0.171.0"},
                  "config/read": {"config": {"model": MODEL, "model_provider": "openai"}},
                  "model/list": {"data": [{"id": MODEL, "model": MODEL, "isDefault": True,
                                           "defaultReasoningEffort": "medium",
                                           "supportedReasoningEfforts": [{"reasoningEffort": "medium"}]}]},
                  "account/read": {"account": {"type": "apiKey"}},
                  "getAuthStatus": {"authMethod": "apikey", "authToken": "fixture"},
                  "thread/start": {"thread": {"id": "fixture"}, "model": MODEL, "serviceTier": None,
                                   "modelProvider": "openai", "approvalPolicy": p.get("approvalPolicy"),
                                   "approvalsReviewer": p.get("approvalsReviewer"), "reasoningEffort": "medium",
                                   "sandbox": {"type": "workspaceWrite"}},
                  "turn/start": {"turn": {"id": "turn"}}}.get(method, {})
        emit({"id": frame["id"], "result": result})
        if method == "turn/start":
            turn()


if __name__ == "__main__":
    main()
