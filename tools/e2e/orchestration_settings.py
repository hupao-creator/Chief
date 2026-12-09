"""Save and revisit routing choices through the connected Settings panel."""
import threading

from adapter import wait_for
from report import save


def open_roles(desktop):
    desktop.request({"name": "settings.open"})
    desktop.stable(lambda s: s["page"] == "settings" and "orchestration" in s["settingsSections"])
    desktop.request({"name": "settings.select", "section": "orchestration"})


def role_controls(state):
    return {c["id"].removeprefix("orchestration."): c for c in state.get("settings", {}).get("controls", [])
            if c["id"].startswith("orchestration.")}


def journey(desktop):
    def controls(state):
        return {control["id"]: control for control in state.get("settings", {}).get("controls", [])
                if control["enabled"] and not control["pending"]}

    def ready(key, matches=lambda c: True):
        ident = "orchestration." + key
        state = desktop.stable(lambda s: ident in controls(s) and matches(controls(s)[ident]))
        return state, controls(state)[ident]

    def operate(control, operation, value=None):
        desktop.request({"name": "settings.control", "controlId": control["id"], "handle": control["handle"],
                         "operation": operation, "value": value})

    def set_value(key, value, operation="set"):
        _, control = ready(key)
        if control["value"] != value:
            operate(control, operation, value)
        return ready(key, lambda c: c["value"] == value)[0]

    def open_tab():
        desktop.stable(lambda s: s["page"] == "overview")
        open_roles(desktop)
        ready("role.add")

    def close_and_wait(matches):
        revision = desktop.session.runtime.state()["settingsRevision"]
        desktop.request({"name": "settings.close"})
        desktop.stable(lambda s: s["page"] == "overview")
        # Closing starts an asynchronous settings write. An unrelated settings
        # revision can arrive before the one carrying this visit’s edits.
        return wait_for(desktop.session.runtime.state,
                        lambda state: state["settingsRevision"] > revision and matches(state["settings"]["moku"]), 30)

    peer = desktop.session.peer
    thread = peer.receipts["bench_create_01"]["threadId"]

    def badge(kind, expected=None):
        def matches(state):
            badges = state.get("overview", {}).get("mountedAgentBadges", {})
            card = badges.get(thread, {})
            return (state["page"] == "overview" and card.get("kind") == kind and bool(card.get("text"))
                    and (expected is None or expected == card["text"]))
        state = desktop.stable(matches)
        return state["overview"]["mountedAgentBadges"][thread]

    def activate(key):
        operate(ready(key)[1], "activate")

    def generating(outcome):
        release = threading.Event()
        count = len(peer.role_requests)
        peer.role_responses.append((outcome, release))
        activate("role.finish")
        try:
            wait_for(lambda: len(peer.role_requests), lambda actual: actual == count + 1, 30)
            pending, cancel = ready("role.cancelGeneration")
            # Check every roster control, including disabled ones.
            ids = [row["id"] for row in pending["settings"]["controls"]]
            assert not any(key.startswith("orchestration.role.edit.") for key in ids), ids
            assert not desktop.session.runtime.state()["settings"]["moku"].get("taskRoles")
            if outcome == "cancel":
                operate(cancel, "activate")
                ready("role.whenToUse", lambda c: c["value"] == purpose)
            return pending
        finally:
            release.set()

    # Give the coordinator a different reasoning choice from the existing worker.
    # The external request is independent evidence of which profile did the generation.
    runtime = desktop.session.runtime
    published = runtime.invoke("harness:dispatch-options", [])["codex"]
    entry = next(m for m in published if m["model"] == peer.model)
    chief_effort = next(e for e in entry["thinking"]["efforts"] if e != peer.effort)
    current = runtime.state()
    chief = current["settings"]["moku"]["executionHarnesses"]["codex"]["threadSettings"]
    chief.pop("effort", None)
    chief["thinking"] = {"mode": "effort", "effort": chief_effort}
    result = runtime.invoke("app:update-settings", [{"settings": current["settings"],
                                                     "expectedSettingsRevision": current["settingsRevision"]}])
    assert result["status"] == "saved", result
    before = badge("model")
    open_tab()
    activate("role.add")
    activate("role.harness.codex")
    _, model_picker = ready("role.model", lambda c: any(o["enabled"] for o in c["options"]))
    assert {o["id"] for o in model_picker["options"] if o["id"]} == {m["model"] for m in published}, model_picker
    model_id, thinking_id = peer.model, peer.effort
    set_value("role.model", model_id, "select")
    set_value("role.thinking", thinking_id, "select")
    activate("role.next")
    purpose = "When a change is ready for review"
    edited = set_value("role.whenToUse", purpose)
    ids = {c["id"] for c in edited["settings"]["controls"]}
    assert not any(ident.startswith("orchestration.allow.") for ident in ids), ids
    assert not {"orchestration.role.name", "orchestration.role.instructions"} & ids, ids
    save(desktop.session.output / "orchestration-edited.json", edited)
    cancelled = generating("cancel")
    rejected = generating("invalid")
    retry, _ = ready("role.finish")
    assert controls(retry)["orchestration.role.whenToUse"]["value"] == purpose
    successful = generating("success")
    save(desktop.session.output / "orchestration-generation.json", {
        "cancelled": cancelled, "rejected": rejected, "retry": retry, "successful": successful,
        "requests": peer.role_requests})
    assert all(r["model"] == peer.model and (r["reasoning"] or {}).get("effort") == chief_effort
               for r in peer.role_requests), peer.role_requests
    role_name = peer.role_example["name"]
    desktop.stable(lambda s: any(c["id"].startswith("orchestration.role.edit.") and c["label"] == role_name
                                 for c in controls(s).values()))
    state = close_and_wait(lambda moku: any(role.get("whenToUse") == purpose for role in moku.get("taskRoles", [])))
    policy = state["settings"]["moku"]
    save(desktop.session.output / "orchestration-saved.json",
         {"revision": state["settingsRevision"], "policy": policy})
    roles = policy["taskRoles"]
    assert len(roles) == 1, roles
    role = roles[0]
    assert role["name"] == role_name and role["avatar"] == peer.role_example["avatar"], role
    assert (role["whenToUse"], role["harnessId"], role["options"]["model"]) == (purpose, "codex", model_id), role
    matched = badge("role", role_name)

    open_tab()
    operate(ready("role.edit." + role["id"], lambda c: c["label"] == role_name)[1], "activate")
    ready("role.whenToUse", lambda c: c["value"] == purpose)
    activate("role.back")
    ready("role.model", lambda c: c["value"] == model_id)
    reopened, picker = ready("role.thinking", lambda c: c["value"] == thinking_id)
    save(desktop.session.output / "orchestration-reopened.json", reopened)
    other = next(o["id"] for o in picker["options"] if o["enabled"] and o["id"] != thinking_id)
    set_value("role.thinking", other, "select")
    activate("role.next")
    updated = "When a release candidate is ready"
    set_value("role.whenToUse", updated)
    activate("role.finish")
    ready("role.edit." + role["id"], lambda c: c["label"] == role_name)
    state = close_and_wait(lambda moku: any(r["id"] == role["id"] and r["whenToUse"] == updated for r in moku.get("taskRoles", [])))
    changed, = state["settings"]["moku"]["taskRoles"]
    assert changed["avatar"] == role["avatar"] and changed["name"] == role_name
    assert changed["options"]["thinking"] != role["options"]["thinking"] and len(peer.role_requests) == 3
    restored = badge("model", before["text"])
    save(desktop.session.output / "orchestration-card.json",
         {"threadId": thread, "initial": before, "matched": matched, "afterThinkingChanged": restored})
    open_tab()
    activate("role.edit." + role["id"])
    activate("role.remove")
    cleared = close_and_wait(lambda moku: not moku.get("taskRoles"))
    policy = cleared["settings"]["moku"]
    save(desktop.session.output / "orchestration-cleared.json",
         {"revision": cleared["settingsRevision"], "policy": policy})
    assert not policy.get("taskRoles"), policy
    background_controls(desktop)


def background_controls(desktop):
    desktop.request({"name": "settings.open"})
    desktop.stable(lambda s: s["page"] == "settings")

    def rows(state):
        return {control["id"]: control for control in state.get("settings", {}).get("controls", [])}

    def activate(row):
        desktop.request({"name": "settings.control", "controlId": row["id"], "handle": row["handle"],
                         "operation": "activate", "value": None})

    evidence = {}
    for owner in ("tag.settings", "report.settings"):
        desktop.request({"name": "settings.select", "section": owner})
        state = desktop.stable(lambda s: owner + ".independent" in rows(s))
        assert (owner + ".off" in rows(state)) == (owner == "report.settings")
        if not rows(state)[owner + ".independent"]["value"]:
            activate(rows(state)[owner + ".independent"])
        prefix = owner + ".codex."
        state = desktop.stable(lambda s: prefix + "advancedOptions" in rows(s))
        advanced = rows(state)[prefix + "advancedOptions"]
        if not advanced["value"]:
            desktop.request({"name": "settings.control", "controlId": advanced["id"], "handle": advanced["handle"],
                             "operation": "set", "value": True})
        state = desktop.stable(lambda s: prefix + "serviceTier" in rows(s))
        assert prefix + "permissionMode" not in rows(state), rows(state)
        evidence[owner] = state
        original = owner + (".off" if owner == "report.settings" else ".inherit")
        activate(rows(state)[original])
        desktop.stable(lambda s: original in rows(s) and rows(s)[original]["value"])
    save(desktop.session.output / "background-role-controls.json", evidence)
    desktop.request({"name": "settings.close"})
    desktop.stable(lambda s: s["page"] == "overview")
