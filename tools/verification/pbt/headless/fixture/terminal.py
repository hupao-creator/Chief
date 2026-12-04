"""Order a typed Chief input against the native result of an ordinary terminal notice."""
from concurrent.futures import ThreadPoolExecutor
import threading

from service import equal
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
            work.result(timeout=14)
            native = control.wait("input", marker=marker)
            admitted = service.execution(chief, "running")
            equal(native["priority"], "next" if admitted == notice else "now", "input ownership at native write")
            if timing in ("after", "prewrite"):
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
    with control.condition:
        equal(sum(e.get("marker") == marker for e in control.events), 1, "one native copy after settlement")
    equal(service.thread(sibling)["observation"]["latestExecution"], None, "unaddressed ordinary scope")
    print(f"terminal timing={timing} outcome='accepted' reusedNotice={admitted == notice}")
