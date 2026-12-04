"""Drive the isolated foreground Chief window through actual macOS keyboard and AX input."""
from contextlib import contextmanager
import json
from pathlib import Path
import select
import subprocess
import time

from adapter import wait_for
from collection import activate
from lifecycle import Blocked
from reading.public import content
from report import save


def journey(desktop, executable, reports, thread, initial, latest):
    session = desktop.session
    driver = session.root / "vim-keyboard"
    subprocess.run(["xcrun", "swiftc", "-warnings-as-errors", Path(__file__).with_name("vim_keyboard.swift"),
                    "-o", driver], check=True, timeout=60)
    with keyboard(session, executable, driver) as input_event:
        source_pointer_replay(desktop, input_event, reports, thread, latest)
        pointer_replay(desktop, input_event)
        overview, _, _ = select_library(desktop, input_event)
        for key in "hjkl":
            input_event("key", key)
            current = desktop.stable(lambda s: s["page"] == "overview")
            assert current["overview"]["sceneKey"] == overview["overview"]["sceneKey"]
            assert current["overview"]["selectedRailId"] == overview["overview"]["selectedRailId"]
        prefs = session.profile / "desktop-preferences.json"
        assert "vimNavigationEnabled" not in json.loads(prefs.read_text())
        input_event("hold")
        try:
            assert not numbered_labels(input_event), "Numbers appeared with the default preference"
        finally:
            input_event("release")
        desktop.request({"name": "settings.open"})
        desktop.stable(lambda s: s["page"] == "settings")
        general = desktop.general_settings()
        assert next(c["value"] for c in general["settings"]["controls"] if c["id"] == "general.vimNavigation") is False
        desktop.change_setting(general, "general.vimNavigation", "set", True)
        assert json.loads(prefs.read_text())["vimNavigationEnabled"] is True
        desktop.request({"name": "settings.close"})
        desktop.stable(lambda s: s["page"] == "overview")

    desktop.close()
    launch_args = session.app.args
    session.stop(session.app, "app")
    socket = session.root / "ui.sock"
    socket.unlink(missing_ok=True)
    session.app = session.spawn(launch_args, "app")
    wait_for(socket.exists, bool, 40)
    activate(session)
    desktop.reconnect()
    with keyboard(session, executable, driver) as input_event:
        for fullscreen in (True, False):
            input_event("fullscreen", "on" if fullscreen else "off")
            wait_for(lambda: input_event("is-fullscreen"), lambda value: value == fullscreen, 8)
            desktop.stable(lambda _: desktop.completed_fullscreen is fullscreen)
            _, folders, library = select_library(desktop, input_event)
            index = next(i for i, folder in enumerate(folders) if folder["id"] == library)
            outward, inward = ("l", "h") if index + 1 < len(folders) else ("h", "l")
            input_event("key", outward)
            other = folders[index + 1 if index + 1 < len(folders) else index - 1]
            desktop.stable(lambda s: s["selectedFilterId"] in folder_filters(other))
            input_event("key", inward)
            desktop.stable(lambda s: s["selectedFilterId"] in folder_filters(folders[index]))
            input_event("hold")
            try:
                wait_for(lambda: numbered_labels(input_event), bool, 8)
            finally:
                input_event("release")
            pointer_replay(desktop, input_event, navigate=True)
            input_event("key", "i")
            editor = wait_for(lambda: input_event("editor"), lambda e: "value" in e, 8)
            for key in "hjkl":
                input_event("key", key)
            wait_for(lambda: input_event("editor"), lambda e: e.get("value") == editor["value"] + "hjkl", 5)
            input_event("key", "esc")
            desktop.stable(lambda s: not s["overview"]["dock"]["inputOpen"])
        source_pointer_replay(desktop, input_event, reports, thread, latest)
        exercise(desktop, reports, thread, initial, latest, input_event)


@contextmanager
def keyboard(session, executable, driver):
    bundle = executable.parents[2]
    log = session.output / f"vim-driver-{session.app.pid}.log"
    with log.open("w") as errors, subprocess.Popen([driver, str(session.app.pid), bundle, session.nonce],
             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors, text=True) as process:
        def input_event(operation, *values):
            process.stdin.write(json.dumps([operation, *values]) + "\n")
            process.stdin.flush()
            if not select.select([process.stdout], [], [], 8)[0]:
                raise TimeoutError("No reply from the isolated keyboard driver")
            response = process.stdout.readline()
            with (session.output / "vim-input.jsonl").open("a") as trace:
                trace.write(json.dumps({"atNS": time.monotonic_ns(), "pid": session.app.pid, "operation": operation,
                                        "args": values, "output": response}) + "\n")
            if not response:
                message = log.read_text().strip()
                if process.wait(timeout=2) == 2:
                    raise Blocked(message)
                raise AssertionError(message)
            return json.loads(response)

        try:
            yield input_event
        finally:
            process.stdin.close()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()


def numbered_labels(input_event):
    return {item["id"].removeprefix("vim-number-"): item["title"] for item in input_event("list")
            if item["id"].startswith("vim-number-")}


def select_library(desktop, input_event):
    overview = desktop.stable(lambda s: s["page"] == "overview" and s["overview"]["filters"])
    library = str(desktop.session.peer.collection_projects[0].resolve())
    folders = [f for f in overview["overview"]["filters"] if f["kind"] == "directory"]
    library_id = next(f["id"] for f in folders if f["scope"] == library)
    if overview["selectedFilterId"] != library_id or overview["overview"]["selectedRailId"] is not None:
        desktop.request({"name": "filter.select", "filterId": library_id})
    overview = desktop.stable(lambda s: s["page"] == "overview"
                              and s["selectedFilterId"] == library_id and s["overview"]["selectedRailId"] is None
                              and s["overview"]["mountedCardIds"]
                              and not s["overview"]["layingOut"] and s["overview"]["stage"] is None)
    wait_for(lambda: input_event("window-focused"), bool, 8)
    return overview, folders, library_id


def folder_filters(folder):
    return {folder["id"], *(child["id"] for child in folder["children"])}


def pointer_replay(desktop, input_event, navigate=False):
    overview, folders, library = select_library(desktop, input_event)
    if navigate:
        rail = overview["overview"]["rail"]
        for target in rail[:rail.index("running") + 1]:
            input_event("key", "j")
            desktop.stable(lambda s: s["overview"]["selectedRailId"] == target)
        input_event("hold")
        input_event("release")
    else:
        input_event("click", "overview-status-running")
        desktop.stable(lambda s: s["overview"]["selectedRailId"] == "running")
    other = next(folder for folder in folders if folder["id"] != library)
    input_event("click", other["id"])
    desktop.stable(lambda s: s["selectedFilterId"] in folder_filters(other))
    input_event("click", library)
    library_folder = next(folder for folder in folders if folder["id"] == library)
    tag = library_folder["children"][0]["id"]
    overview = desktop.stable(lambda s: s["selectedFilterId"] in (library, tag))
    if overview["overview"]["selectedRailId"] == tag:
        select_library(desktop, input_event)
    input_event("click", tag)
    overview = desktop.stable(lambda s: s["overview"]["selectedRailId"] == tag and not s["overview"]["layingOut"]
                              and s["overview"]["stage"] is None)
    card = next(c for c in overview["overview"]["cards"] if c.get("ref", {}).get("typeId") == "agent" and c["activatable"])
    input_event("click", "overview-card-" + card["id"])
    desktop.stable(lambda s: s["selectedThread"] == card["ref"] and s["reading"]["entranceAdmitted"])
    desktop.request({"name": "overview.show"})
    desktop.stable(lambda s: s["page"] == "overview")
    select_library(desktop, input_event)


def turn(state, execution):
    return any(c["role"] == "turn" and c["value"].get("executionId") == execution
               and c["value"].get("state") == "ready" for c in state["reading"]["controls"])


def source_pointer_replay(desktop, input_event, reports, thread, latest):
    report = next(r for r in reports if len(r["view"]["relatedExecutions"]) == 2)
    sources = report["view"]["relatedExecutions"]
    identifiers = {"report-source-" + source["executionId"] for source in sources}

    def visible():
        return {item["id"] for item in input_event("list") if item["role"] == "AXButton"}

    # Attach system accessibility to the mounted workspace before changing its page.
    wait_for(lambda: input_event("dump"),
             lambda items: any(item["id"] == "overview-status-running" for item in items), 8)
    desktop.request({"name": "thread.open", **report["ref"]})
    desktop.stable(lambda s: s["selectedThread"] == report["ref"] and s["reading"]["entranceAdmitted"])
    for source in reversed(sources):
        wait_for(visible, identifiers.issubset, 8)
        input_event("click", "report-source-" + source["executionId"])
        expected = latest if source["thread"]["threadId"] == thread else source["executionId"]
        desktop.stable(lambda s: s["selectedThread"] == report["ref"] and turn(s, expected)
                       and s["overview"]["dock"]["inputOpen"])
        input_event("click", "report-sources-back")
        desktop.stable(lambda s: s["selectedThread"] == report["ref"] and not turn(s, expected)
                       and not s["overview"]["dock"]["inputOpen"])
    wait_for(visible, identifiers.issubset, 8)
    desktop.request({"name": "overview.show"})
    desktop.stable(lambda s: s["page"] == "overview")


def exercise(desktop, reports, thread, initial, latest, input_event):
    session = desktop.session
    output = session.output

    def labels():
        return numbered_labels(input_event)

    def hold(count=1):
        wait_for(lambda: input_event("window-focused"), bool, 8)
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

    overview, _, library_id = select_library(desktop, input_event)
    initial_numbers = hold()
    release()
    assert initial_numbers
    hold()
    input_event("command-key", ",")
    input_event("release")
    page("settings")
    input_event("key", "esc")
    page("overview")
    hold()
    input_event("command-key", "c")
    wait_for(labels, lambda value: not value, 5)
    release()
    overview = page("overview")
    for key in "HJKL":
        input_event("key", key)
        current = page("overview")
        assert current["overview"]["sceneKey"] == overview["overview"]["sceneKey"]
        assert current["overview"]["selectedRailId"] == overview["overview"]["selectedRailId"]
    rail = overview["overview"]["rail"]
    assert len(rail) > 2 and overview["overview"]["selectedRailId"] is None, overview["overview"]
    input_event("key", "k")
    assert page("overview")["overview"]["selectedRailId"] is None
    # Start in the whole folder, traverse the rail forward, then visit both wraps.
    for key, destinations in (("j", rail + rail[:1]), ("k", rail[-1:]), ("j", rail[:1])):
        for target in destinations:
            input_event("key", key)
            desktop.stable(lambda s: s["overview"]["selectedRailId"] == target and s["overview"]["rail"] == rail)

    spaces = overview["overview"]["filters"]
    assert len(spaces) > 1, spaces
    index = next(i for i, space in enumerate(spaces) if space["id"] == library_id)
    before, library, after = spaces[:index], spaces[index], spaces[index + 1:]
    for key, destinations in (("l", after + before + [library]), ("h", before[::-1] + after[::-1] + [library])):
        for target in destinations:
            input_event("key", key)
            desktop.stable(lambda s: s["selectedFilterId"] in folder_filters(target))
        assert page("overview")["overview"]["selectedRailId"] == rail[0]
    overview = page("overview")
    unread = {f["id"]: f["unreadCount"] for f in overview["overview"]["filters"]}
    cards = hold()
    release()
    assert {f["id"]: f["unreadCount"] for f in page("overview")["overview"]["filters"]} == unread
    assert hold() == cards
    [collection_number] = [k for k, title in cards.items() if title in {"Super Thread collection", "Super Thread 合集"}]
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
    overview = page("overview")
    input_event("key", "i")
    editor = wait_for(lambda: input_event("editor"), lambda e: "value" in e, 6)
    for key in "hjkl":
        input_event("key", key)
    overview_draft = wait_for(lambda: input_event("editor"),
                              lambda e: e.get("value") == editor["value"] + "hjkl", 5)["value"]
    input_event("key", "esc")
    wait_for(lambda: input_event("editor"), lambda e: not e, 5)
    current = page("overview")
    assert current["overview"]["sceneKey"] == overview["overview"]["sceneKey"]
    assert current["overview"]["selectedRailId"] == overview["overview"]["selectedRailId"]
    save(output / "vim-navigation.json", {"cards": cards, "members": members, "member": member,
         "report": report["ref"], "sources": sources, "sourceThread": thread,
         "cited": initial, "opened": latest, "sent": sent, "submitted": submitted, "returnedTo": "overview", "sourceDraftAfterCancel": draft, "unreadOnCancel": unread,
         "overviewDraft": overview_draft})
