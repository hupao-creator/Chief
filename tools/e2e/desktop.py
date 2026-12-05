"""Interact with real mounted controls; semantic observations are not pixels."""
import json
import math
import time

from adapter import wait_for
from client import Client
from report import save


class Desktop:
    def __init__(self, session):
        self.session = session
        self.client = Client(session.root / "ui.sock")

    def close(self):
        self.client.close()

    def reconnect(self):
        # Operator input may outlive the server's idle connection deadline.
        # Reconnect before a fresh observation, never retry a mutating action.
        self.client.close()
        self.client = Client(self.session.root / "ui.sock")

    def request(self, action=None):
        result = self.client.request(action)
        with (self.session.output / "ui-events.jsonl").open("a") as stream:
            stream.write(json.dumps({"atNS": time.monotonic_ns(), "action": action, "response": result}) + "\n")
        if result["pid"] != self.session.app.pid:
            raise RuntimeError("UI response came from a different process")
        if result.get("ok") is not True:
            raise AssertionError(f"UI rejected operation: {result.get('error')}")
        self.completed_fullscreen = result.get("completedFullScreen")
        return result["snapshot"]

    def stable(self, predicate=lambda s: True):
        deadline, since = time.monotonic() + 30, None
        while time.monotonic() < deadline:
            state = self.request()
            if state and state["mounted"] and not state["transitioning"] and predicate(state):
                if since is None:
                    since = time.monotonic()
                if time.monotonic() - since >= .2:
                    return state
            else:
                since = None
            time.sleep(.1)
        raise TimeoutError("mounted UI postcondition did not settle; see ui-events.jsonl")

    @staticmethod
    def has_turn(state, execution, destination="current"):
        controls = state.get("reading", {}).get("controls", [])
        route = any(c["role"] == "conversation" and c["value"].get("destination") == destination
            and c["value"].get("selectedRow") == "turn:" + execution
            and c["value"].get("transitioning") is False for c in controls)
        return route and any(c["role"] == "turn" and c["value"].get("executionId") == execution
            and c["value"].get("state") == "ready" and c["value"].get("visibleRowCount", 0) > 0
            for c in controls)

    def overview_scroll(self, thread):
        def settled(state):
            overview = state["overview"]
            return (state["page"] == "overview" and state["runtimeAvailable"]
                    and "overview.scroll" in state["actions"] and not overview["layingOut"]
                    and any(card.get("ref", {}).get("threadId") == thread
                            and card["id"] in overview["mountedCardIds"] for card in overview["cards"]))

        state = self.stable(settled)
        save(self.session.output / "overview-leading.json", state)
        initial = state["overview"]["camera"]
        placements = state["overview"]["placements"]
        assert {p["id"] for p in placements} == {c["id"] for c in state["overview"]["cards"]}
        viewport = initial["viewport"]
        width = max(p["column"] + p["columns"] for p in placements) * 336 - 16
        height = max(p["row"] + p["rows"] for p in placements) * 212 - 16
        inset = 32 if viewport["width"] <= 620 else 64
        usable_width = viewport["width"] - 2 * inset
        if usable_width <= 0:
            inset, usable_width = 0, viewport["width"]
        projected_width = width * initial["scale"]
        fits = projected_width + 2 * min(16, inset) <= viewport["width"]
        maximum = 0 if fits else projected_width - usable_width
        left = (viewport["width"] - projected_width) / 2 if fits else inset
        assert math.isclose(initial["maximumOffset"], maximum, abs_tol=.01)
        assert math.isclose(initial["x"], left, abs_tol=.01) and initial["scrollOffset"] == 0
        assert initial["y"] >= 0 and initial["y"] + height * initial["scale"] <= viewport["height"] + .01
        if not self.session.peer.collection_projects:
            assert {p["id"] for p in placements} == {row["id"] for row in self.session.runtime.state()["threads"]
                if row.get("tags") and row["directoryScope"] == str(self.session.peer.overview_project.resolve())}
            assert maximum > 0, "dense workspace did not exercise overflow"

        def scroll(distance, expected, filename):
            self.request({"name": "overview.scroll", "distance": distance})
            state = self.stable(settled)
            camera = state["overview"]["camera"]
            assert math.isclose(camera["scrollOffset"], expected, abs_tol=.01)
            assert math.isclose(camera["x"], left - expected, abs_tol=.01)
            assert camera["y"] == initial["y"] and camera["scale"] == initial["scale"]
            save(self.session.output / filename, state)

        scroll(10000, maximum, "overview-trailing.json")
        self.request({"name": "settings.open"})
        covered = self.stable(lambda s: s["page"] == "settings")
        assert "overview.scroll" not in covered["actions"]
        self.request({"name": "settings.close"})
        restored = self.stable(settled)
        save(self.session.output / "overview-uncovered.json", restored)
        assert restored["overview"]["camera"]["scrollOffset"] == maximum
        scroll(-10000, 0, "overview-start.json")

    def overview_filters(self, thread):
        created = {receipt["threadId"] for receipt in self.session.peer.receipts.values()}
        catalog = self.session.runtime.state()
        scopes = {row["id"]: row["directoryScope"] for row in catalog["threads"] if row["id"] in created}
        assert set(scopes) == created
        sources = {row["id"]: row["view"]["relatedExecutions"] for row in catalog["applicationThreads"]
                   if row["ref"]["typeId"] == "report.document" and not row["archived"]}
        covered = {ref["thread"]["threadId"] for refs in sources.values() for ref in refs}
        assert covered == set(self.session.peer.report_sources)
        eligible = {row["id"] for row in catalog["threads"] if row["id"] in created and row.get("tags")} - covered
        scope = scopes[thread]
        if self.session.peer.overview_project:
            assert scope == str(self.session.peer.overview_project.resolve())
            assert len(created - eligible) == 1
        def agents_in(scope):
            return {task for task in eligible if scopes[task] == scope}

        def settled(status, space, expected):
            def matches(state):
                overview = state["overview"]
                cards = overview["cards"]
                agents = {card["ref"]["threadId"] for card in cards if card.get("ref", {}).get("typeId") == "agent"}
                statuses = ["running", "unread", "all", "completed"] if space["scope"] == "inbox" else ["running", "unread"]
                return (state["page"] == "overview" and "overview.filters.activate" in state["actions"]
                        and state["selectedFilterId"] == space["id"] and overview["status"] == status
                        and set(overview["controls"]["status"]) == set(statuses)
                        and overview["rail"][-len(statuses):] == statuses
                        and not overview["layingOut"]
                        and set(overview["mountedCardIds"]) == {card["id"] for card in cards}
                        and agents == expected)
            return self.stable(matches)

        def activate(group, control):
            self.request({"name": "overview.filters.activate", "group": group, "id": control})

        top = self.stable(lambda s: s["page"] == "overview" and s["overview"]["filters"])["overview"]["filters"]
        current = next(f for f in top if f["scope"] == scope)
        other = next(f for f in top if f["scope"] != scope)
        initial = settled("all", current, agents_in(scope))
        assert "all" not in initial["overview"]["controls"]["directory"]
        activate("status", "running")
        running = settled("running", current, set())
        assert not running["overview"]["cards"]
        activate(other["kind"], other["id"])
        if other["kind"] == "directory" and other["children"]:
            # First entry selects the first visible tag. Click the current
            # folder again to exercise its whole-folder membership below.
            first_tag = other["children"][0]["id"]
            self.stable(lambda s: s["selectedFilterId"] == first_tag)
            activate("directory", other["id"])
        folder = settled("all", other, agents_in(other["scope"]))
        if other["scope"] == "inbox":
            activate("status", "completed")
            other_filtered = settled("completed", other, agents_in(other["scope"]))
        else:
            activate("status", "running")
            other_filtered = settled("running", other, set())
        activate("directory", current["id"])
        remembered = settled("running", current, set())
        activate("directory", current["id"])
        restored = settled("all", current, agents_in(scope))
        save(self.session.output / "overview-filters.json", {
            "taskScopes": scopes, "reportSources": sources, "initial": initial, "running": running, "directory": folder,
            "otherFiltered": other_filtered, "rememberedRunning": remembered, "restored": restored})

    def read(self, thread, initial, followup):
        overview = self.stable(lambda s: s["page"] == "overview" and s["runtimeAvailable"])
        target = next(t for t in overview["threads"] if t["threadId"] == thread)
        self.request({"name": "thread.open", "threadId": thread, "typeId": target["typeId"]})
        save(self.session.output / "ui-initial.json", self.stable(lambda s: self.has_turn(s, initial)))
        # External input uses the public Runtime path. Only reader navigation and
        # the mounted result are claimed as UI coverage, never composer submission.
        latest = followup()
        # The turn and its asynchronously mounted TOC have separate admission.
        # Wait for the actual history control, not just the new content seat.
        state = self.stable(lambda s: self.has_turn(s, latest) and any(
            c["role"] == "history.open" and c["value"] == "turn:" + initial
            for c in s["reading"]["controls"]))
        save(self.session.output / "ui-current.json", state)
        control = next(c for c in state["reading"]["controls"] if c["role"] == "history.open" and c["value"] == "turn:" + initial)
        self.request({"name": "reading.control", "controlId": control["id"], "handle": control["handle"],
                      "operation": "activate", "value": None})
        save(self.session.output / "ui-history.json", self.stable(lambda s: self.has_turn(s, initial, "history")))
        self.request({"name": "navigation.back"})
        save(self.session.output / "ui-return.json", self.stable(lambda s: self.has_turn(s, latest)))
        self.request({"name": "overview.show"})
        save(self.session.output / "ui-overview.json", self.stable(lambda s: s["page"] == "overview"))

    def chief_controls(self):
        overview = self.stable(lambda s: s["page"] == "overview" and "moku.input.toggle" in s["actions"])
        hidden = {t["id"] for t in self.session.runtime.state()["threads"] if t.get("moku") or t.get("mokuHistory")}
        assert hidden and hidden.isdisjoint(t["threadId"] for t in overview["threads"])
        rejected = {}
        for name in ("moku.history.toggle", "moku.note.toggle"):
            assert name not in overview["actions"]
            result = self.client.request({"name": name})
            assert result["ok"] is False and result["error"]["code"] == "invalid_request"
            assert result["snapshot"]["page"] == "overview"
            rejected[name] = result
        self.request({"name": "moku.input.toggle"})
        composer = self.stable(lambda s: s["page"] == "overview" and s["overview"]["dock"]["inputOpen"])
        self.request({"name": "moku.input.toggle"})
        self.stable(lambda s: not s["overview"]["dock"]["inputOpen"])
        save(self.session.output / "chief-controls.json", {"composer": composer, "rejected": rejected})

    def general_settings(self):
        self.request({"name": "settings.select", "section": "general"})
        ids = {"general.theme", "general.vimNavigation", "general.fullScreenWallpaper"}
        return self.stable(lambda s: s["settingsSection"] == "general" and
                           ids == {c["id"] for c in s["settings"]["controls"] if c["enabled"]})

    def change_setting(self, state, control_id, operation, value):
        control = next(c for c in state["settings"]["controls"] if c["id"] == control_id)
        self.request({"name": "settings.control", "controlId": control_id, "handle": control["handle"],
                      "operation": operation, "value": value})
        return self.stable(lambda s: any(c["id"] == control_id and c["value"] == value
                                         for c in s["settings"]["controls"]))

    def settings(self):
        def wait_for_chief():
            state = self.stable(lambda s: s["page"] == "settings")
            assert state["settingsSection"] == "moku", state["settingsSection"]
            assert state["settingsSections"] == ["moku", "orchestration", "tag.settings", "report.settings", "general"], state["settingsSections"]

        state = self.stable()
        if state["page"] != "overview":
            self.request({"name": "overview.show"})
            self.stable(lambda s: s["page"] == "overview")
        self.request({"name": "settings.open"})
        wait_for_chief()
        default = self.general_settings()
        assert {c["id"]: c["value"] for c in default["settings"]["controls"]} == {
            "general.theme": "system", "general.vimNavigation": False, "general.fullScreenWallpaper": False}
        evidence = {"defaults": default}
        state = default
        for theme in ("dark", "light", "system"):
            state = self.change_setting(state, "general.theme", "select", theme)
            expected = default["settings"]["appearance"] if theme == "system" else theme
            evidence[theme] = self.stable(lambda s: s["settings"]["appearance"] == expected)
        save(self.session.output / "settings-general.json", evidence)
        self.request({"name": "settings.select", "section": "moku"})

        effort = "moku.effort"

        def chief_form():
            state = self.stable(lambda s: any(c["id"] == effort and c["enabled"] and not c["pending"]
                                              for c in s["settings"]["controls"]))
            ids = [c["id"] for c in state["settings"]["controls"]]
            assert not any("routingPreset" in key or "routingGuidance" in key for key in ids), ids
            return state

        state = chief_form()
        control = next(c for c in state["settings"]["controls"] if c["id"] == effort)
        expected = next(o["id"] for o in control["options"] if o["enabled"] and o["id"] and o["id"] != control["value"])
        save(self.session.output / "settings-before.json", state)
        edited = self.change_setting(state, effort, "select", expected)
        save(self.session.output / "settings-edited.json", edited)
        self.request({"name": "settings.close"})
        self.stable(lambda s: s["page"] == "overview")
        def saved_effort(s):
            profile = s["settings"]["moku"]["executionHarnesses"]["codex"]["threadSettings"]
            thinking = profile.get("thinking") or {}
            return "none" if thinking.get("mode") == "off" else thinking.get("effort", profile.get("effort"))

        persisted = wait_for(self.session.runtime.state, lambda s: saved_effort(s) == expected, 30)
        actual = saved_effort(persisted)
        save(self.session.output / "settings-persisted.json", {"expected": expected, "actual": actual,
             "revision": persisted["settingsRevision"]})
        assert actual == expected, "mounted effort did not persist through public state:load"
        # Reopen the panel on a profile last saved by a client with Custom selected.
        legacy = persisted["settings"]
        legacy["moku"].update(routingPreset="custom", routingGuidance="Legacy routing text")
        result = self.session.runtime.invoke("app:update-settings", [{"settings": legacy,
            "expectedSettingsRevision": persisted["settingsRevision"]}])
        assert result["status"] == "saved" and result["settings"]["moku"]["routingPreset"] == "custom"
        self.request({"name": "settings.open"})
        wait_for_chief()
        reopened = chief_form()
        assert any(c["id"] == effort and c["value"] == expected for c in reopened["settings"]["controls"])
        save(self.session.output / "settings-reopened.json", reopened)
        self.request({"name": "settings.close"})
        self.stable(lambda s: s["page"] == "overview")
