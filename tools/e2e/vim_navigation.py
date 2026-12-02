"""Drive the isolated foreground Chief window through actual macOS keyboard and AX input."""
import json
from pathlib import Path
import select
import subprocess
import time

from adapter import wait_for
from lifecycle import Blocked
from reading.public import content
from report import save


def journey(desktop, executable, reports, thread, initial, latest):
    session = desktop.session
    output = session.output
    driver = session.root / "vim-keyboard"
    subprocess.run(["xcrun", "swiftc", "-warnings-as-errors", Path(__file__).with_name("vim_keyboard.swift"),
                    "-o", driver], check=True, timeout=60)
    bundle = executable.parents[2]

    log = output / "vim-driver.log"
    with log.open("w") as errors, subprocess.Popen([driver, str(session.app.pid), bundle, session.nonce],
             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors, text=True) as process:
        def input_event(operation, *values):
            process.stdin.write(json.dumps([operation, *values]) + "\n")
            process.stdin.flush()
            if not select.select([process.stdout], [], [], 8)[0]:
                raise TimeoutError("No reply from the isolated keyboard driver")
            response = process.stdout.readline()
            with (output / "vim-input.jsonl").open("a") as trace:
                trace.write(json.dumps({"atNS": time.monotonic_ns(), "operation": operation,
                                        "args": values, "output": response}) + "\n")
            if not response:
                message = log.read_text().strip()
                if process.wait(timeout=2) == 2:
                    raise Blocked(message)
                raise AssertionError(message)
            return json.loads(response)

        try:
            exercise(desktop, reports, thread, initial, latest, input_event)
        finally:
            process.stdin.close()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()


def exercise(desktop, reports, thread, initial, latest, input_event):
    session = desktop.session
    output = session.output

    def labels():
        return {item["id"].removeprefix("vim-number-"): item["title"] for item in input_event("list")
                if item["id"].startswith("vim-number-")}

    def hold(count=1):
        input_event("hold")
        try:
            values = wait_for(labels, lambda value: len(value) >= count, 7)
        except TimeoutError:
            save(output / "vim-window.json", input_event("dump"))
            raise
        width = len(str(len(values)))
        assert set(values) == {str(i).zfill(width) for i in range(1, len(values) + 1)}, values
        return values

    def release():
        input_event("release")
        wait_for(labels, lambda value: not value, 5)

    def choose(number):
        for digit in number:
            input_event("command-key", digit)
        release()

    def page(name):
        return desktop.stable(lambda s: s["page"] == name)

    def read(report):
        return desktop.stable(lambda s: s["selectedThread"] == report and s["reading"]["entranceAdmitted"])

    def turn(state, execution):
        return any(c["role"] == "turn" and c["value"].get("executionId") == execution
                   and c["value"].get("state") == "ready" for c in state["reading"]["controls"])

    overview = page("overview")
    library = str(session.peer.collection_projects[0].resolve())
    folders = [f for f in overview["overview"]["filters"] if f["kind"] == "directory"]
    library_id = next(f["id"] for f in folders if f["scope"] == library)
    desktop.request({"name": "filter.select", "filterId": library_id})
    page("overview")
    input_event("hold")
    time.sleep(.55)
    assert not labels(), "Numbers appeared with the default preference"
    release()
    desktop.request({"name": "settings.open"})
    page("settings")
    wait_for(lambda: input_event("list"), lambda nodes: any(n["id"] == "settings-vim-navigation" for n in nodes), 8)
    input_event("press", "settings-vim-navigation")
    prefs = session.profile / "desktop-preferences.json"
    wait_for(lambda: json.loads(prefs.read_text()), lambda p: p.get("vimNavigationEnabled") is True, 5)
    desktop.request({"name": "settings.close"})
    overview = desktop.stable(lambda s: s["page"] == "overview" and s["reading"]["windowActive"]
                              and not s["overview"]["layingOut"] and s["overview"]["stage"] is None)
    initial_numbers = hold()
    release()
    assert initial_numbers
    hold()
    input_event("command-key", "c")
    wait_for(labels, lambda value: not value, 5)
    release()
    rail = overview["overview"]["rail"]
    if len(rail) > 1:
        if overview["overview"]["selectedRailId"] is None:
            input_event("key", "J")
            desktop.stable(lambda s: s["overview"]["selectedRailId"] == rail[0])
        input_event("key", "J")
        desktop.stable(lambda s: s["overview"]["selectedRailId"] == rail[1])
        input_event("key", "K")
        desktop.stable(lambda s: s["overview"]["selectedRailId"] == rail[0])
    overview = page("overview")
    index = next(i for i, f in enumerate(folders) if f["id"] == library_id)
    outward, inward = ("L", "H") if index + 1 < len(folders) else ("H", "L")
    input_event("key", outward)
    desktop.stable(lambda s: s["overview"]["sceneKey"] != overview["overview"]["sceneKey"])
    input_event("key", inward)
    desktop.stable(lambda s: s["overview"]["sceneKey"] == overview["overview"]["sceneKey"])
    overview = page("overview")
    unread = {f["id"]: f["unreadCount"] for f in overview["overview"]["filters"]}
    cards = hold()
    release()
    assert {f["id"]: f["unreadCount"] for f in page("overview")["overview"]["filters"]} == unread
    assert hold() == cards
    collection_number = next(k for k, title in cards.items() if "collection" in title.lower() or "合集" in title)
    choose(collection_number)
    page("collection")
    members = hold()
    member_number, member_title = next(iter(members.items()))
    input_event("press", "vim-number-" + member_number)
    release()
    member = next(r["ref"] for r in reports if r["title"] == member_title)
    read(member)
    input_event("key", "esc")
    page("collection")
    input_event("key", "esc")
    page("overview")

    # Set up a particular two-source report. Its earlier citation deliberately
    # differs from the latest run. All source selection is real keyboard input.
    report = next(r for r in reports if len(r["view"]["relatedExecutions"]) == 2)
    desktop.request({"name": "thread.open", **report["ref"]})
    read(report["ref"])
    sources = hold(2)
    assert len(sources) == 2
    release()
    read(report["ref"])
    position = next(i for i, ref in enumerate(report["view"]["relatedExecutions"]) if ref["thread"]["threadId"] == thread)
    number = sorted(sources)[position]
    hold(2)
    choose(number)
    desktop.stable(lambda s: s["selectedThread"] == report["ref"] and turn(s, latest)
                   and s["overview"]["dock"]["inputOpen"])
    input_event("key", "i")
    wait_for(lambda: input_event("editor"), lambda e: e.get("value") == "", 8)
    for key in ("j", "return", "k"):
        input_event("key", key)
    draft = "j\nk"
    wait_for(lambda: input_event("editor"), lambda e: e.get("value") == draft, 5)
    input_event("key", "esc")
    wait_for(lambda: input_event("editor"), lambda e: not e, 5)
    assert hold(2) == sources
    release()
    desktop.stable(lambda s: turn(s, latest))
    input_event("key", "i")
    wait_for(lambda: input_event("editor"), lambda e: e.get("value") == draft, 6)
    input_event("key", "esc")
    input_event("key", "K")
    desktop.stable(lambda s: s["selectedThread"] == report["ref"] and turn(s, initial))
    input_event("key", "J")
    desktop.stable(lambda s: s["selectedThread"] == report["ref"] and turn(s, latest))
    input_event("key", "esc")
    desktop.stable(lambda s: s["selectedThread"] == report["ref"] and not turn(s, latest))
    input_event("key", "esc")
    page("overview")
    standalone = hold()
    ordinary = next(label for label, title in standalone.items() if title.startswith("E2E review "))
    choose(ordinary)
    desktop.stable(lambda s: s["selectedThread"]["threadId"] == thread and desktop.has_turn(s, latest))
    input_event("key", "K")
    desktop.stable(lambda s: turn(s, initial))
    input_event("key", "J")
    desktop.stable(lambda s: desktop.has_turn(s, latest) and s["overview"]["dock"]["inputOpen"])
    input_event("key", "i")
    wait_for(lambda: input_event("editor"), lambda e: "value" in e, 6)
    input_event("key", "j")
    submitted = wait_for(lambda: input_event("editor"), lambda e: e.get("value", "").endswith("j"), 5)["value"]
    input_event("command-key", "return")

    def latest_run():
        catalog = session.runtime.state()
        record = next(t for t in catalog["threads"] if t["id"] == thread)
        return record["observation"]["latestExecution"]

    sent = wait_for(latest_run, lambda r: r["executionId"] != latest and r["status"] == "completed", 45)["executionId"]
    snapshot = content(session.runtime, thread, {"kind": "turn", "key": "turn:" + sent})
    persisted = next(t for t in snapshot["value"]["state"]["turns"] if t["executionId"] == sent)
    assert any(m.get("role") == "user" and m.get("content") == submitted for m in persisted["messages"])
    desktop.stable(lambda s: desktop.has_turn(s, sent))
    if "value" in input_event("editor"):
        input_event("key", "esc")
    input_event("key", "esc")
    page("overview")
    save(output / "vim-navigation.json", {"cards": cards, "members": members, "member": member,
         "report": report["ref"], "sources": sources, "sourceThread": thread,
         "cited": initial, "opened": latest, "sent": sent, "submitted": submitted, "returnedTo": "overview", "sourceDraftAfterCancel": draft, "unreadOnCancel": unread})
