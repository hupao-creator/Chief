"""Exercise separate native windows on one isolated, populated profile."""
from contextlib import ExitStack, contextmanager
import fcntl
import json
import os
from pathlib import Path
import sys
import time
from types import SimpleNamespace
import uuid

ROOT = Path(__file__).resolve().parents[2]
sys.path.extend(str(ROOT / "tools" / name) for name in ("benchmarks", "native-interaction"))

from adapter import wait_for
from collection import activate, enable_agent
from desktop import Desktop
from operator_input import bundle
from report import save


def prepare(session, completed):
    """Use public Runtime commands and the external peer to make real folder, Inbox and Report cards."""
    peer = session.peer
    peer.prepare_overview(count=4, project_count=3)
    project = peer.overview_project
    explicit = session.root / "Explicit"
    explicit.mkdir()
    session.runtime.invoke("moku:submit", [{"input": {"parts": [{"kind": "text",
        "text": "BENCHMARK CREATE 4 completed tasks " + session.nonce}]}}])
    wait_for(lambda: peer.receipts, lambda values: len(values) == 4, 60)
    ids = [peer.receipts[f"bench_create_{n:02}"]["threadId"] for n in range(1, 5)]
    for thread in ids:
        completed(session, thread)
    peer.tagged_ids = set(ids)
    peer.tag_names = dict(zip(ids, ["Plan", "Build", "Plan", "Plan"]))
    enable_agent(session, "tag", True)
    catalog = wait_for(session.runtime.state, lambda state: peer.tagged_ids <= {
        row["id"] for row in state["threads"] if row.get("tags")}, 90)
    enable_agent(session, "tag", False)
    peer.collection_projects = [project, explicit]
    source = next(row for row in catalog["threads"] if row["id"] == ids[2])
    peer.report_sources = {source["id"]: source["observation"]["latestExecution"]["executionId"]}
    enable_agent(session, "report", True)
    reports = wait_for(lambda: [row for row in session.runtime.state()["applicationThreads"]
                                if row["ref"]["typeId"] == "report.document"], bool, 90)
    enable_agent(session, "report", False)
    assert len(reports) == 1 and reports[0]["scope"] == str(project.resolve())
    return str(project.resolve()), reports[0]["ref"], ids


def journey(session, app, scope, report, agent, other, next_execution):
    """The folder contains one report and two standalone completed Agents."""
    prefs = session.profile / "desktop-preferences.json"
    evidence = {}
    report_key = "report.document:" + report["threadId"]
    agent_ref = {"typeId": "agent", "threadId": agent}
    first = next(row["observation"]["latestExecution"]["executionId"]
                 for row in session.runtime.state()["threads"] if row["id"] == agent)

    def stage(name, view, state):
        evidence[name] = {"pid": view.session.app.pid, "state": state,
                          "preferences": json.loads(prefs.read_text())}
        save(session.output / "shared-reading.json", evidence)

    def launch(name, stack):
        client = SimpleNamespace(root=session.root / name, output=session.output / name, nonce=uuid.uuid4().hex)
        client.root.mkdir(mode=0o700)
        client.output.mkdir()
        exe = bundle(app, client)
        socket = client.root / "ui.sock"
        client.app = session.spawn([exe, "--runtime", session.binary, "--data-dir", session.profile,
                                    "--automation-socket", socket], name)
        wait_for(socket.exists, bool, 40)
        activate(client)
        desktop = Desktop(client)
        stack.callback(desktop.close)
        desktop.stable(lambda s: s["page"] == "overview" and s["runtimeAvailable"] and s["overview"]["filters"])
        return desktop

    def folder(state):
        return next(f for f in state["overview"]["filters"] if f["scope"] == scope and f["kind"] == "directory")

    def card_ids(state):
        return {card["ref"]["threadId"] for card in state["overview"]["cards"]}

    def observe(view, name, count, cards=None):
        def ready(s):
            return (s["page"] == "overview" and not s["overview"]["layingOut"]
                    and folder(s)["unreadCount"] == count and (cards is None or
                    (s["overview"]["status"] == "unread" and card_ids(s) == cards
                     and set(s["overview"]["mountedCardIds"]) == cards)))
        state = view.stable(ready)
        stage(name, view, state)
        return state

    def open_thread(view, ref):
        view.request({"name": "thread.open", **ref})
        return view.stable(lambda s: s["selectedThread"] == ref and s["reading"]["entranceAdmitted"])

    def read_agent(view, execution):
        activate(view.session)
        view.reconnect()
        open_thread(view, agent_ref)
        ready = view.stable(lambda s: s["reading"]["foreground"] and view.has_turn(s, execution))
        stage("read-" + execution, view, ready)
        view.request({"name": "overview.show"})
        view.stable(lambda s: s["page"] == "overview")

    @contextmanager
    def competing_writer():
        descriptor = os.open(session.profile, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX)
            yield
        finally:
            os.close(descriptor)

    def observe_paused_report(view):
        # This short report has the five-second minimum dwell. Observe a full
        # interval in the background, including any deferred deadline callback.
        end = time.monotonic() + 6
        while time.monotonic() < end:
            reading = view.request()["reading"]
            assert not reading["foreground"] and reading["collectionEligibility"]["lastQualifiedAt"] is None
            time.sleep(0.2)

    with ExitStack() as stack:
        b = launch("B", stack)
        # First-tag admission can select a child. This journey needs both the
        # Plan and Build tasks in the parent folder before either client reads.
        def select_folder(view):
            view.request({"name": "filter.select", "filterId": folder(view.request())["id"]})
            view.stable(lambda state: {agent, other, report["threadId"]} <= card_ids(state))

        select_folder(b)
        observe(b, "B-before", 3)
        a = launch("A", stack)
        select_folder(a)
        open_thread(a, report)
        activate(a.session)
        a.stable(lambda state: state["reading"]["foreground"])
        with competing_writer():
            activate(b.session)
            a.stable(lambda state: not state["reading"]["foreground"])
            observe_paused_report(a)
        observe_paused_report(a)
        stage("A-background-after-writer-release", a, a.request())
        activate(a.session)

        def qualified_report(state):
            reading = state["reading"]
            if not reading["sceneFocused"] or not reading["windowActive"]:
                activate(a.session)
                return False
            return reading["foreground"] and reading["collectionEligibility"]["lastQualifiedAt"] is not None

        qualified = a.stable(qualified_report)
        stage("A-qualified", a, qualified)
        a.request({"name": "overview.show"})
        observe(a, "A-closed-report", 2)
        saved = evidence["A-closed-report"]["preferences"]["applicationCollectionReading"][report_key]
        assert saved["lastClosedAt"] == saved["lastQualifiedAt"] and saved["staysCollected"] is False

        # A paused writer holds the same directory lock as DesktopPreferences.
        # The older window must still finish navigating and answer a snapshot.
        b.reconnect()
        with competing_writer():
            before = json.loads(prefs.read_text())
            background = open_thread(b, {"typeId": "agent", "threadId": other})
            assert not background["reading"]["foreground"]
            stage("B-opened-while-writer-held", b, background)
            assert json.loads(prefs.read_text()) == before and before.get("selectedThreadId") != other
        wait_for(lambda: json.loads(prefs.read_text()), lambda state: state.get("selectedThreadId") == other, 20)
        stage("B-opened-other-agent", b, background)
        disk = evidence["B-opened-other-agent"]["preferences"]
        assert disk["selectedThreadId"] == other and disk["applicationCollectionReading"][report_key] == saved
        b.request({"name": "overview.show"})
        observe(b, "B-returned", 2)
        assert "selectedThreadId" not in evidence["B-returned"]["preferences"]

        activate(b.session)
        observe(b, "B-before-E1", 2)
        read_agent(a, first)
        b.reconnect()
        # Enter Unread while A still owns focus. This exercises entry separately
        # from the refocus below, which takes place with Unread already open.
        b.request({"name": "overview.filters.activate", "group": "status", "id": "unread"})
        after = observe(b, "B-entered-unread", 1, {other})
        assert next(t for t in folder(after)["children"] if t["tag"] == "Plan")["unreadCount"] == 0

        second = next_execution(agent, first)
        assert second != first
        b.reconnect()
        after = observe(b, "B-new-version", 2, {agent, other})
        assert next(t for t in folder(after)["children"] if t["tag"] == "Plan")["unreadCount"] == 1
        read_agent(a, second)
        b.reconnect()
        activate(b.session)
        observe(b, "B-refocused-in-unread", 1, {other})

        c = launch("C", stack)
        state = observe(c, "C-cold", 1)
        card = next(row for row in state["overview"]["cards"] if row["ref"] == report)
        eligibility = card["collectionEligibility"]
        assert eligibility["defaultsToCollection"] is False
        assert abs(eligibility["lastQualifiedAt"] - 1000 * saved["lastQualifiedAt"]) < 0.001
        assert evidence["C-cold"]["preferences"]["applicationCollectionReading"][report_key] == saved
        assert len({view.session.app.pid for view in (a, b, c)}) == 3

        # In ordinary browsing a peer read clears the badge while the card
        # stays mounted. This is a different projection from the Unread list.
        other_execution = next(row["observation"]["latestExecution"]["executionId"]
                               for row in session.runtime.state()["threads"] if row["id"] == other)
        activate(a.session)
        a.reconnect()
        open_thread(a, {"typeId": "agent", "threadId": other})
        a.stable(lambda s: s["reading"]["foreground"] and a.has_turn(s, other_execution))
        a.request({"name": "overview.show"})
        observe(a, "A-read-last-agent", 0)
        activate(c.session)
        c.reconnect()
        final = observe(c, "C-refocused-in-folder", 0)
        assert card_ids(final) == card_ids(state) and other in final["overview"]["mountedCardIds"]
        assert all(tag["unreadCount"] == 0 for tag in folder(final)["children"])


def main():
    import argparse
    from build import validate
    from gate.runner import lease
    from gate.ux import native_lease
    from lifecycle import Session
    from run import completed, send

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", required=True, type=Path)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    with lease(), native_lease():
        output = args.output.resolve()
        output.mkdir(mode=0o700, parents=True, exist_ok=False)
        runtime, app = args.runtime.resolve(), args.app.resolve()
        save(output / "artifacts.json", {"runtime": validate(runtime), "app": validate(app)})
        session = Session(runtime, output, uuid.uuid4().hex, lambda phase, **fields: print(phase, fields, flush=True))
        try:
            session.prepare()
            session.start()
            session.configure()
            scope, report, ids = prepare(session, completed)

            def next_execution(thread, previous):
                receipt = send(session, thread, previous, "BENCH ITEM 01: E2E FOLLOWUP " + session.nonce)
                completed(session, thread, receipt["executionId"])
                return receipt["executionId"]

            journey(session, app, scope, report, ids[0], ids[1], next_execution)
        finally:
            cleanup = session.close()
            save(output / "cleanup.json", cleanup)
        assert cleanup["ok"], cleanup
        save(output / "result.json", {"status": "passed"})


if __name__ == "__main__":
    main()
