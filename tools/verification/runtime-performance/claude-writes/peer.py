"""Claude stream-json peer. Each gate lets the collector observe committed state."""
import json
import sys
import time
from pathlib import Path

home = Path.home()


def emit(value):
    print(json.dumps(value), flush=True)


def gate(name):
    deadline = time.monotonic() + 45
    while not (home / name).exists():
        if time.monotonic() > deadline:
            raise TimeoutError(name)
        time.sleep(.01)


if "--version" in sys.argv:
    print("2.1.0 (Claude Code)")
    sys.exit(0)

for line in sys.stdin:
    message = json.loads(line)
    if message["type"] == "control_request":
        method = message["request"]["subtype"]
        value = {"models": [{"value": "fixture-model", "supportsEffort": False}]} if method == "initialize" else {}
        if method == "get_settings":
            value = {"applied": {"model": "fixture-model"}}
        emit({"type": "control_response", "response": {"subtype": "success", "request_id": message["request_id"], "response": value}})
    elif message["type"] == "user":
        emit(message)  # Native replay of the admitted command UUID.
        result = {"type": "result", "user_message_uuid": message["uuid"], "session_id": message["session_id"],
                  "subtype": "success", "is_error": False}
        if "Run the SQLite fixture" not in str(message["message"]["content"]):
            emit({**result, "result": "{}"})
            continue
        gate("begin")
        emit({"type": "system", "subtype": "background_tasks_changed", "tasks": []})
        emit({"type": "system", "subtype": "status", "status": "requesting"})
        emit({"type": "stream_event", "event": {"type": "message_start", "message": {"id": "answer"}}})
        emit({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0,
                                               "delta": {"type": "text_delta", "text": "prefix" * 32768}}})
        gate("burst")
        for _ in range(64):
            emit({"type": "diff_update", "diff": "@@ fixture @@"})
            emit({"type": "system", "subtype": "background_tasks_changed", "tasks": []})
            emit({"type": "system", "subtype": "hook_progress", "hook_id": "native"})
        emit({"type": "system", "subtype": "hook_started", "hook_id": "checkpoint", "hook_name": "Checkpoint"})
        gate("finish")
        emit({"type": "system", "subtype": "hook_response", "hook_id": "checkpoint", "exit_code": 0})
        emit({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0,
                                               "delta": {"type": "text_delta", "text": "end"}}})
        emit({"type": "stream_event", "event": {"type": "message_stop"}})
        emit({**result, "result": "prefix" * 32768 + "end"})
