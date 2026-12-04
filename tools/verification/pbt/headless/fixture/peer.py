"""Stdio peers for the external Claude and Codex processes. No device or SDK."""
import base64
import json
import os
from pathlib import Path
import re
import sys
from threading import Lock, Thread
from urllib.request import urlopen

args = sys.argv[1:]
lock = Lock()


def emit(frame):
    with lock:
        print(json.dumps(frame), flush=True)


def event(name, **fields):
    body = json.dumps({"name": name, **fields}).encode()
    with urlopen(os.environ["PBT_CONTROL"], data=body, timeout=45) as response:
        return json.load(response)


def option(key, default):
    return args[args.index(key) + 1] if key in args else default


def tag_observation(texts):
    message = next((text for text in texts if text.startswith("You manage the five-slot tag pool")), None)
    if message is None:
        return None
    instructions, status = message.split("\nStatusbar: ", 1)
    threads = [thread["id"] for thread in json.loads(status)["threads"]]
    if os.environ["PBT_TAG_THREAD"] not in threads:
        return None
    language = re.search(r"Current application output language: [^()]+ \(([^)]+)\)", instructions)
    if not language:
        raise ValueError("Tag input omitted the batch language")
    return {"locale": language[1], "threads": threads, "batchId": instructions.split(" Batch: ", 1)[1],
            "serviceRun": os.environ.get("PBT_TAG_RUN", "initial")}


def claude():
    if "--version" in args:
        print("2.1.0 (Claude Code)")
        return
    if "auth" in args and "status" in args:
        emit({"loggedIn": True, "apiProvider": "firstParty", "authMethod": "api_key",
              "apiKeySource": "ANTHROPIC_API_KEY"})
        return
    model, effort = option("--model", "cedar"), option("--effort", "medium")
    permission = option("--permission-mode", "auto")
    guide = []
    pause_next_probe = False

    def settle(frame, marker, notice, batch):
        if batch:
            event("tag-input", gate="tag-" + frame["uuid"], token=frame["uuid"], **batch)
        if notice is not None:
            event("notice", gate="notice-result", source=notice["threadId"])
        if marker:
            event("input", gate=marker, marker=marker, model=model, effort=effort,
                  cwd=os.getcwd(), permission=permission, guides=guide,
                  priority=frame.get("priority"))
        emit({"type": "result", "subtype": "success", "user_message_uuid": frame["uuid"],
              "is_error": False, "result": "Done."})

    for line in sys.stdin:
        frame = json.loads(line)
        if frame["type"] == "user":
            content = frame["message"]["content"]
            texts = [content] if isinstance(content, str) else [p.get("text", "") for p in content]
            marker = next((text for text in texts if re.fullmatch(r"PBT-INPUT-[A-Z0-9]+", text)), None)
            notice = None
            if os.environ.get("PBT_NOTICE_BARRIER"):
                prefix = "Chief Agent Thread terminal event:\n"
                notice = next((json.loads(text[len(prefix):]) for text in texts if text.startswith(prefix)), None)
                if notice:
                    pause_next_probe = True
            batch = tag_observation(texts) if os.environ.get("PBT_TAG_THREAD") else None
            emit(frame)
            # Only labelled business inputs are held. Catalog and background
            # participants must be able to answer while that execution is running.
            Thread(target=settle, args=(frame, marker, notice, batch), daemon=True).start()
        elif frame["type"] == "control_request":
            request = frame["request"]
            kind = request["subtype"]
            value = {}
            if kind == "initialize":
                guide = re.findall(r"PBT-GUIDE-[0-9]+", request.get("systemPrompt", ""))
                value = {"models": [{"value": name, "supportedEffortLevels": ["low", "medium", "high"]}
                                    for name in ("cedar", "maple")]}
            elif kind == "get_settings":
                if pause_next_probe:
                    pause_next_probe = False
                    event("prewrite", gate="prewrite")
                value = {"applied": {"model": model, "effort": effort}}
            elif kind == "set_model":
                model = request["model"]
            elif kind == "set_permission_mode":
                permission = request["mode"]
            elif kind == "apply_flag_settings":
                effort = request.get("settings", {}).get("effortLevel", effort)
            emit({"type": "control_response", "response": {"subtype": "success",
                  "request_id": frame["request_id"], "response": value}})


def codex():
    name = "relay-fixture"
    if "--version" in args:
        if os.environ.get("PBT_COLD_PROBE"):
            try:
                (Path.home() / "first-probe").touch(exist_ok=False)
            except FileExistsError:
                pass
            else:
                event("cold-probe", gate="first-probe")
                event("probe-released")
        print("codex-cli 0.100.0")
        return
    if args[:2] == ["debug", "models"]:
        emit({"models": [{"slug": name}]})
        return
    claims = {"https://api.openai.com/auth": {"chatgpt_account_id": "fixture", "chatgpt_user_id": "local"}}
    token = "fixture." + base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=") + ".fixture"
    results = {
        "initialize": {"userAgent": "codex/0.100.0"},
        "config/read": {"config": {"model": name, "model_provider": "openai"}},
        "skills/list": {"data": []}, "getAuthStatus": {"authMethod": "chatgpt", "authToken": token},
        "account/read": {"account": {"type": "chatgpt", "planType": "plus"}},
        "account/login/start": {"type": "chatgptAuthTokens"},
        "model/list": {"data": [{"model": name, "isDefault": True, "supportedReasoningEfforts": []}],
                       "nextCursor": None},
        "thread/realtime/listVoices": {"voices": {"v3": ["fixture"]}},
        "thread/start": {"thread": {"id": "relay"}, "model": name, "modelProvider": "openai",
                         "approvalPolicy": "never", "sandbox": {"type": "readOnly"}},
    }

    def speech(session, offer):
        response = event("relay", gate="speech-" + offer, offer=offer)
        if marker := response.get("marker"):
            emit({"method": "thread/realtime/item/completed", "params": {"threadId": "relay",
                  "item": {"id": "segment-" + offer, "role": "user", "type": "transcriptSegment",
                           "realtimeSessionId": session, "text": marker}}})

    for line in sys.stdin:
        frame = json.loads(line)
        if "id" not in frame:
            continue
        method = frame["method"]
        if method == "thread/realtime/start":
            params = frame["params"]
            session, offer = params["realtimeSessionId"], params["transport"]["sdp"]
            emit({"method": "thread/realtime/started", "params": {"threadId": "relay",
                  "realtimeSessionId": session, "version": "v3"}})
            emit({"method": "thread/realtime/sdp", "params": {"threadId": "relay", "sdp": "answer-" + offer}})
            Thread(target=speech, args=(session, offer), daemon=True).start()
        if method == "thread/realtime/stop":
            event("relay-stop", offer=offer, gate="service-drain" if offer == "drain" else None)
        if method in results or method in ("thread/realtime/start", "thread/realtime/stop"):
            emit({"id": frame["id"], "result": results.get(method, {})})
        else:
            emit({"id": frame["id"], "error": {"code": -32601, "message": "fixture has no " + method}})


if Path(sys.argv[0]).name == "claude":
    claude()
else:
    codex()
