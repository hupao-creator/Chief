"""Order a typed Chief input against the native result of an ordinary terminal notice."""
from concurrent.futures import ThreadPoolExecutor
import threading

from service import Rejected, equal
from settings import follow


def exercise(service, control, plan, threads):
    owner, sibling = threads[::(-1 if plan["thread"] else 1)]
    marker = "PBT-INPUT-OVERLAP"
    source = follow(service, owner, "PBT-INPUT-SOURCE")["executionId"]
    control.wait("input", marker="PBT-INPUT-SOURCE", cwd=str(service.root / owner / "project"))
    control.release("PBT-INPUT-SOURCE")
    equal(service.execution(owner, "completed"), source, "ordinary completion")
    control.wait("notice", source=owner)
    chief = next(t["id"] for t in service.state()["threads"] if t.get("moku"))
    notice = service.execution(chief, "running")
    timing = plan["timing"]

    def submit(text):
        return service.invoke("moku:submit", {"input": {"parts": [{"kind": "text", "text": text}]}})

    def messages():
        page = service.content(chief, {"kind": "moku-conversation"})
        return [m["text"] for m in page["messages"] if m["role"] == "user"]

    race = threading.Barrier(2)
    def contender():
        if timing == "concurrent":
            race.wait(timeout=5)
        return submit(marker)

    outcome = "accepted"
    if timing == "after":
        control.release("notice-result")
        equal(service.execution(chief, "completed"), notice, "notice completed before user submit")
    with ThreadPoolExecutor(max_workers=1) as pool:
        work = pool.submit(contender)
        try:
            if timing == "prewrite":
                control.wait("prewrite")
                control.release("notice-result")
                equal(service.execution(chief, "completed"), notice, "native result during settings read")
            elif timing == "concurrent":
                race.wait(timeout=5)
                control.release("notice-result")
            control.release("prewrite")
            try:
                work.result(timeout=14)
            except Rejected as error:
                # The Claude contract permits an ordinary follow-up to lose
                # native admission to settlement. No write or hidden replay
                # may occur, and a fresh input must have a usable successor.
                reasons = ("Claude execution ID was already used", "Claude execution ended before admission",
                           "Claude execution ended before follow-up admission", "Claude execution ended before input admission")
                if timing not in ("concurrent", "prewrite") or not any(reason in str(error) for reason in reasons):
                    raise
                outcome = next(reason for reason in reasons if reason in str(error))
                equal(messages().count(marker), 0, "rejected input in user transcript")
                with control.condition:
                    equal(sum(e.get("marker") == marker for e in control.events), 0, "rejected input at peer")
                equal(service.execution(chief, "completed"), notice, "prior owner retained")
                marker = "PBT-INPUT-FRESH"
                submit(marker)
            native = control.wait("input", marker=marker)
            admitted = service.execution(chief, "running")
            equal(native["priority"], "next" if admitted == notice else "now", "input ownership at native write")
            if timing == "after" or outcome != "accepted":
                if admitted == notice:
                    raise AssertionError("terminal notice received fresh input")
            if timing == "before":
                equal(admitted, notice, "follow-up before notice settlement")
            equal(messages().count(marker), 1, "one accepted user input")
        finally:
            control.release("prewrite")
            control.release("notice-result")
            control.release(marker)
    equal(service.execution(chief, "completed"), admitted, "admitted execution settled")
    equal(service.thread(sibling)["observation"]["latestExecution"], None, "unaddressed ordinary scope")
    print(f"terminal timing={timing} outcome={outcome!r} reusedNotice={admitted == notice}")
