"""Replay Chief Bar's native editor against a private Runtime and loopback Codex provider."""
import argparse
import json
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import uuid

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path[:0] = [str(ROOT / "tools/e2e"), str(ROOT / "tools/benchmarks"), str(ROOT / "tools/verification")]
from adapter import wait_for
from build import validate
from gate.runner import lease
from gate.ux import native_lease
from lifecycle import Session
from native_replay import NativeReplay
from provider import declared_tools, find_tool
from reading.public import content
from report import save, sha256


def verify_layout(visit, stage):
    for size, width, height, panel, bottom in (("regular", 1100, 800, 648, 36), ("small", 860, 600, 546, 30)):
        single, multiline = visit[size], visit[size + "Multiline"]
        for frame in (single, multiline):
            for name, expected in (("windowWidth", width), ("windowHeight", height), ("panelHeight", panel),
                                   ("bottomMargin", bottom), ("sameSpeakerGap", 7), ("speakerChangeGap", 14)):
                if abs(frame[name] - expected) > 1:
                    raise AssertionError(f"{size} {name}: expected {expected} pt, measured {frame[name]} pt")
            if frame["topMargin"] < 23 or frame["documentHeight"] <= frame["listHeight"]:
                raise AssertionError(f"Expected overflowing messages inside the Dock margins: {frame}")
        editor_growth = multiline["editorHeight"] - single["editorHeight"]
        list_shrinkage = single["listHeight"] - multiline["listHeight"]
        if editor_growth <= 1 or abs(list_shrinkage - editor_growth) > 1:
            raise AssertionError(f"{size} message list did not make room for the draft: {single}, {multiline}")
        if stage == "send":
            short = visit["short"][size]
            if (short["panelHeight"] >= panel or abs(short["listHeight"] - short["documentHeight"]) > 1
                    or min(short["topGap"], short["bottomGap"]) < -1):
                raise AssertionError(f"{size} short conversation did not fit the date and message bubbles: {short}")


def run(binary, output, send_refresh, failure_resend=False):
    output.mkdir(parents=True, exist_ok=False)
    save(output / "runtime.json", validate(binary))
    save(output / "native-build.json", validate(ROOT / "app/macos/.build/debug/Chief"))

    def event(kind, **fields):
        with (output / "events.jsonl").open("a") as log:
            print(json.dumps({"event": kind, **fields}), file=log)

    session = Session(binary, output, uuid.uuid4().hex, event)
    replay = NativeReplay(ROOT, "ChiefConversationReplay", "com.chief.conversation-replay." + uuid.uuid4().hex)
    messages = [
        "请看一下「展开全文」的效果。图片附件能按原来的比例显示吗？我想在小窗口里也看清截图中的文字。",
        "我会把截图放进展开后的消息里，保留图片的宽高比。改完会用同一张图片分别查看普通窗口和小窗口，核对正文换行和附件的位置。",
        "精简一下状态文案，把「仅运行中」和「仅已完成」改成「运行中」和「已完成」。附件里标出了需要调整的位置。",
        "状态标签已更新。\n中文界面显示「运行中」和「已完成」，英文界面显示 Running 和 Completed。\n我会用普通窗口和最小窗口核对换行、附件和草稿。",
        "截图中标注的两处都已核对，附件仍然跟着这条消息。",
    ]
    if send_refresh:
        messages[0] += "\n" + "\n".join(f"核对项目 {n}" for n in range(1, 19))
    else:
        # Keep the attachment-bearing request long enough to exercise the
        # overflowing conversation at both sizes and send a brief Talk reply.
        messages[2] += "\n" + "\n".join(
            f"检查{size}的{area}。"
            for size in ("普通窗口", "最小窗口")
            for area in ("中文标签", "英文标签", "左侧列表", "任务卡片", "气泡换行", "附件位置", "草稿输入", "阅读位置", "末行文字")
        )
    attachment = "界面标注.png"
    try:
        replay.compile([HERE / "NestedHeaderReplay.swift", HERE / "FilterFacePixels.swift", HERE / "ConversationOpeningMeasurement.swift",
                        ROOT / "demos/moku-panel-transition/ReplaySendButton.swift"])
        save(output / "source.json", {"commit": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True, cwd=ROOT).strip(),
             "changes": subprocess.check_output(["git", "status", "--porcelain"], text=True, cwd=ROOT).splitlines(),
             "appSHA256": sha256(replay.executable)})
        session.prepare()
        shutil.copyfile(ROOT / "app/macos/Sources/Shared/PluginUI/Resources/ChiefOverviewIdle.png", session.root / attachment)
        session.start()
        session.configure()
        peer = session.peer
        save(session.root / "conversation.json", {"messages": messages, "attachment": attachment, "draft": "我再核对一下小窗口。"})
        peer.title = lambda _: "核对窗口截图"
        original = peer.respond
        called = set()

        def respond(request):
            tools = declared_tools(request)
            talk = find_tool(tools, "talk")
            if not talk:
                return original(request)
            inputs = [part.get("text", "") for item in request.get("input", [])
                      for part in item.get("content", []) if isinstance(part, dict)]
            completed = {item.get("call_id") for item in request.get("input", [])
                         if item.get("type") == "function_call_output"}
            if send_refresh and any(messages[2] in text for text in inputs):
                # The native reader releases Talk only after observing both sends.
                wait_for(lambda: (session.root / "allow-reply").exists() or peer.stopping.is_set(), bool, 45)
            create = find_tool(tools, "create_thread")
            calls = [("review", create, peer.creation_arguments(1), messages[0]),
                     ("first", talk, {"text": messages[1]}, messages[0]),
                     ("second", talk, {"text": messages[3]}, messages[2]),
                     ("detail", talk, {"text": messages[4]}, messages[2])]
            for key, tool, args, trigger in calls:
                # A steer can supersede an in-flight model response before its tool runs.
                # Advance the held exchange only on tool outputs in the native request.
                call_id = "chief_" + key
                done = call_id in completed if send_refresh and key in ("second", "detail") else key in called
                if not done and any(trigger.splitlines()[0] in text for text in inputs):
                    called.add(key)
                    return peer.response_events("", {"type": "function_call", "call_id": call_id,
                        "name": tool[0], "namespace": tool[1], "arguments": json.dumps(args)})
            return peer.response_events("Internal execution summary.", None)

        peer.respond = respond
        if failure_resend:
            run_failure_resend(session, replay, output, messages[0])
            return
        session.runtime.invoke("moku:submit", [{"input": {"parts": [{"kind": "text", "text": messages[0]}]}}])
        threads = wait_for(session.runtime.state, lambda state: any(not t.get("moku") for t in state["threads"]), 50)["threads"]
        owner = next(t["id"] for t in threads if t.get("moku"))

        def page():
            return content(session.runtime, owner, {"kind": "moku-conversation"})["value"]["messages"]

        history = [messages[0], "Thread started", *messages[1:]]
        initial = wait_for(page, lambda rows: [m["text"] for m in rows] == history[:3], 50)
        save(output / "previous-messages.json", initial)
        child = initial[1]["dispatch"]["startedThreadId"]
        if not any(r.get("threadId") == child and r["status"] == "accepted" for r in initial[1]["targetReceipts"]):
            raise AssertionError("Expected an accepted first input for the new task in the Runtime page")
        if send_refresh:
            try:
                status = replay.run(["--live-conversation", session.profile, "--send-refresh", session.process.pid], timeout=95)
            finally:
                session.process.send_signal(signal.SIGCONT)
                (session.root / "allow-reply").touch()
            if status or not (replay.workspace / "evidence/conversation-refresh.json").exists():
                raise RuntimeError("Send refresh replay failed: " + (replay.root / "stdout.log").read_text()[-1500:])
            rows = page()
            save(output / "runtime-refresh.json", rows)
            if ([r["text"] for r in rows] != [*history[:4], *messages[2:]]
                    or [r.get("attachments", []) for r in rows] != [[], [], [], [], [attachment], [], []]
                    or len({r["id"] for r in rows}) != len(rows)):
                raise AssertionError("Repeated sends or their Talk replies did not persist exactly once")
            return
        for stage in ("send", "restart"):
            if stage == "restart":
                session.stop(session.process, "runtime before restart")
                session.start()
            status = replay.run(["--live-conversation", session.profile] + (["--restart"] if stage == "restart" else []), timeout=95)
            receipt = replay.workspace / "evidence" / ("conversation-" + stage + ".json")
            if status or not receipt.exists():
                raise RuntimeError(f"{stage} replay did not finish: " + (replay.root / "stdout.log").read_text()[-1500:])
            verify_layout(json.loads(receipt.read_text()), stage)
            rows = page()
            if [r["text"] for r in rows] != history or [r["role"] for r in rows] != ["user", "chief", "chief", "user", "chief", "chief"]:
                raise AssertionError("Persistent conversation differs from the submitted messages and acknowledged Talks")
            if [r.get("attachments", []) for r in rows] != [[], [], [], [attachment], [], []]:
                raise AssertionError("The attachment name did not follow its submitted message")
            ids = [r["id"] for r in rows]
            if len(set(ids)) != len(ids) or [r["createdAt"] for r in rows] != sorted(r["createdAt"] for r in rows):
                raise AssertionError("Conversation order or identities are inconsistent")
            if stage == "send":
                sent = rows
            elif rows != sent:
                raise AssertionError("Restart changed the committed conversation")
            save(output / ("runtime-" + stage + ".json"), rows)
    finally:
        try:
            replay.export(output)
        finally:
            replay.close()
            cleanup = session.close()
            save(output / "cleanup.json", cleanup)
            if not cleanup["ok"]:
                raise RuntimeError(f"Isolated replay cleanup failed: {cleanup}")


def run_failure_resend(session, replay, output, prompt):
    reply = "这次请求已完成。"
    save(session.root / "conversation.json", {"messages": [prompt, reply], "attachment": "", "draft": "下一条消息的草稿"})
    peer = session.peer
    original = peer.respond
    def page():
        owner = next(t["id"] for t in session.runtime.state()["threads"] if t.get("moku"))
        return content(session.runtime, owner, {"kind": "moku-conversation"})["value"]["messages"]

    def respond(request):
        talk = find_tool(declared_tools(request), "talk")
        if not talk:
            return original(request)
        # Only a new, durably admitted user send advances this scenario.
        turn = sum(row["role"] == "user" for row in page())
        if turn < 3:
            diagnostic = "401 Unauthorized" if turn < 2 else "429 Too Many Requests"
            response = peer.response_events("", None)[0]
            return [response, {"type": "response.failed", "response": {
                **response["response"], "status": "failed", "error": {
                    "code": "invalid_prompt", "message": diagnostic + ": PRIVATE-FIXTURE-DIAGNOSTIC"}}}]
        if any(item.get("call_id") == "recovered" for item in request.get("input", [])):
            return peer.response_events("Done.", None)
        return peer.response_events("", {"type": "function_call", "call_id": "recovered",
            "name": talk[0], "namespace": talk[1], "arguments": json.dumps({"text": reply})})

    peer.respond = respond
    session.runtime.invoke("moku:submit", [{"input": {"parts": [{"kind": "text", "text": prompt}]}}])
    wait_for(page, lambda rows: any(row.get("resendState") == "ready" for row in rows), 40)
    status = replay.run(["--live-conversation", session.profile, "--failure-resend"], timeout=100)
    rows = page()
    save(output / "failure-conversation.json", rows)
    if status or len(rows) != 6 or [r["role"] for r in rows] != ["user", "chief"] * 3:
        raise AssertionError("Window resend did not preserve the six expected conversation rows")
    if ([r["text"] for r in rows[::2]] != [prompt] * 3 or rows[-1]["text"] != reply or
            [r.get("resendState") for r in rows[1:4:2]] != ["sent", "sent"] or
            [r["failureCode"] for r in rows[1:4:2]] != ["authentication", "rate-limit"] or
            "PRIVATE-FIXTURE" in json.dumps(rows) or "resendRequest" in json.dumps(rows)):
        raise AssertionError("Resend changed the original, leaked diagnostics, or lost its receipt")
    session.stop(session.process, "runtime before restart")
    session.start()
    if page() != rows:
        raise AssertionError("Restart changed the failure history")
    for failure in rows[1:4:2]:
        try:
            session.runtime.invoke("moku:resend", [{"threadId": failure["threadId"], "failureId": failure["failureId"]}])
        except ValueError as error:
            if "no longer available to resend" in str(error):
                continue
            raise
        raise AssertionError("A consumed retry was admitted twice")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", type=Path, default=ROOT / ".build/e2e/chief-runtime")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--send-refresh", action="store_true", help="hold admission and replies across panel and compact sends")
    parser.add_argument("--failure-resend", action="store_true", help="resend Chief failures in the Bar and conversation")
    args = parser.parse_args()
    with lease(), native_lease():
        run(args.runtime.resolve(), args.output.resolve(), args.send_refresh, args.failure_resend)
