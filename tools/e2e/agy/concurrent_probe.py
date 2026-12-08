"""Keep a native command in flight while Chief refreshes the active Thread's model picker."""
import json
from concurrent.futures import ThreadPoolExecutor
import threading
import time

from adapter import wait_for
from gemini import Gemini
from reading.public import content


class ConcurrentProbe(Gemini):
    prompt = "Verify the concurrent Antigravity model refresh with the replay command."
    command = "printf started > agy-started && sleep 35 && printf finished > agy-finished"
    waiting = "Waiting for the command."
    answer = "Concurrent refresh completed."

    def __init__(self):
        super().__init__()
        self.phases = []
        self.finished_file = None
        self.lock = threading.Lock()

    def response_parts(self, body):
        if self.stage != "concurrent":
            return super().response_parts(body)
        if self.prompt not in json.dumps(body["contents"]) or "run_command" not in json.dumps(body.get("tools", [])):
            return [{"text": "OK"}]
        with self.lock:
            phase = "command" if not self.phases else "finished" if self.finished_file.is_file() else "waiting"
            self.phases.append(phase)
        if phase == "command":
            return [{"functionCall": {"id": "concurrent-command", "name": "run_command",
                    "args": {"CommandLine": self.command, "toolSummary": "Wait during a model refresh",
                             "WaitMsBeforeAsync": 45000}}}]
        # agy can background a long command and ask the planner for its next
        # action. Keep the original prompt open while Settings starts a probe.
        if not self.release.wait(50):
            raise TimeoutError("the replay did not release the concurrent prompt")
        return [{"text": self.answer if phase == "finished" else self.waiting}]


def restarts(home):
    return {f"{p.name}: {line}" for p in (home / ".gemini").rglob("acp-*.log")
            for line in p.read_text(errors="replace").splitlines() if "interrupted by server restart" in line}


def concurrent_probe(runtime, gateway, thread_id, workspace, home):
    def latest():
        return next(t["observation"]["latestExecution"] for t in runtime.state()["threads"] if t["id"] == thread_id)

    before = latest()["executionId"]
    prior_restarts = restarts(home)
    gateway.finished_file = workspace / "agy-finished"
    gateway.stage = "concurrent"
    runtime.invoke("thread:follow-up", [{"threadId": thread_id, "input": {"parts": [{"kind": "text", "text": gateway.prompt}]}}])
    turn = wait_for(latest, lambda t: t["executionId"] != before and t["status"] == "waiting-for-user", 30)
    request = turn["interactions"][0]
    if request.get("description", "").partition("\n")[0] != gateway.command:
        raise ValueError("unexpected command at the permission boundary")
    allow = next(a for a in request["actions"] if a["intent"] == "allow"
                 and a["label"].lower() in {"allow", "allow once", "allow this time", "run", "run once", "yes", "yes, once"})
    runtime.invoke("thread:interaction-respond", [{"threadId": thread_id, "executionId": turn["executionId"],
                   "interactionId": request["id"], "actionId": allow["id"]}])
    wait_for(lambda: (workspace / "agy-started").is_file(), bool, 10)
    # Native restart recovery depends on the persisted running summary. A fresh
    # shell request does not exercise that boundary on agy 1.5.20.
    time.sleep(20)
    if latest()["status"] != "running" or (workspace / "agy-finished").exists():
        raise RuntimeError("the overlapping native command is no longer in flight")

    with ThreadPoolExecutor(max_workers=1) as pool:
        refresh = pool.submit(runtime.invoke, "harness:settings-presentation",
                              [{"scope": "thread", "threadId": thread_id, "refresh": True}])
        try:
            # A broken adapter can finish the probe early and revive this task.
            # Record native recovery before the temporary profile is removed.
            time.sleep(3)
            early = refresh.done()
        finally:
            gateway.release.set()
        catalog = refresh.result(timeout=30)["value"]
    finished = wait_for(latest, lambda t: t["status"] in {"completed", "failed", "interrupted"}, 30)
    wait_for(lambda: (workspace / "agy-finished").is_file(), bool, 45)
    rows = content(runtime, thread_id, {"kind": "turn", "key": turn["executionId"]})["value"]["turns"][0]["blocks"]
    replies = [b["text"].strip() for b in rows if b["kind"] == "assistant"]
    expected = ([gateway.waiting] if "waiting" in gateway.phases else []) + [gateway.answer]
    evidence = {"refreshFinishedDuringPrompt": early, "modelCount": len(catalog.get("models", [])),
                "plannerPhases": gateway.phases, "nativeRestarts": sorted(restarts(home) - prior_restarts),
                "taskStatus": finished["status"], "assistantReplies": replies,
                "marker": (workspace / "agy-finished").read_text()}
    print(json.dumps(evidence), flush=True)
    if (early or not evidence["modelCount"] or evidence["nativeRestarts"]
            or gateway.phases not in (["command", "finished"], ["command", "waiting", "finished"])
            or finished["status"] != "completed" or " ".join(" ".join(replies).split()) != " ".join(expected)
            or evidence["marker"] != "finished"):
        raise RuntimeError("the model refresh interrupted or repeated native task work")
