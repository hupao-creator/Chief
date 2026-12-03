"""Save and revisit routing choices through the connected Settings panel."""
from adapter import wait_for
from report import save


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
        desktop.request({"name": "settings.open"})
        desktop.stable(lambda s: s["page"] == "settings" and
                       "orchestration" in s["settingsSections"])
        desktop.request({"name": "settings.select", "section": "orchestration"})
        ready("allow.harness")

    def close_and_wait(matches):
        revision = desktop.session.runtime.state()["settingsRevision"]
        desktop.request({"name": "settings.close"})
        desktop.stable(lambda s: s["page"] == "overview")
        # Closing starts an asynchronous settings write. An unrelated settings
        # revision can arrive before the one carrying this visit’s edits.
        return wait_for(desktop.session.runtime.state,
                        lambda state: state["settingsRevision"] > revision and matches(state["settings"]["moku"]), 30)

    open_tab()
    set_value("allow.harness", "codex", "select")
    operate(ready("role.add")[1], "activate")
    purpose = "When a change is ready for review"
    edited = set_value("role.whenToUse", purpose)
    ids = {c["id"] for c in edited["settings"]["controls"]}
    assert not {"orchestration.role.name", "orchestration.role.instructions"} & ids, ids
    set_value("role.harness", "codex", "select")
    _, model_picker = ready("role.model", lambda c: any(o["enabled"] for o in c["options"]))
    usable = {o["id"] for o in model_picker["options"] if o["enabled"]}

    set_value("allow.restrict", True)
    prefix = "orchestration.allow.model."
    def visible_models(state):
        return {ident.removeprefix(prefix): control for ident, control in controls(state).items()
                if ident.startswith(prefix) and ident.removeprefix(prefix) in usable}

    rows = visible_models(desktop.stable(visible_models))
    model_id, row = next(iter(rows.items()))
    assert row["value"] is False, "newly restricted models must start unselected"
    operate(row, "activate")
    ready("allow.model." + model_id, lambda c: c["value"] is True)
    _, picker = ready("role.model", lambda c: any(o["id"] == model_id and o["enabled"] for o in c["options"]))
    assert [o["id"] for o in picker["options"] if o["enabled"]] == [model_id], picker
    set_value("role.model", model_id, "select")
    _, thinking = ready("role.thinking", lambda c: bool(c["value"]))
    thinking_id = next((o["id"] for o in thinking["options"] if o["enabled"] and o["id"] != thinking["value"]),
                       thinking["value"])
    edited = set_value("role.thinking", thinking_id, "select")
    save(desktop.session.output / "orchestration-edited.json", edited)
    state = close_and_wait(lambda moku: moku.get("modelAllowlists", {}).get("codex") == [{"model": model_id}]
                           and any(role.get("whenToUse") == purpose for role in moku.get("taskRoles", [])))
    policy = state["settings"]["moku"]
    save(desktop.session.output / "orchestration-saved.json",
         {"revision": state["settingsRevision"], "policy": policy})
    assert policy["modelAllowlists"]["codex"] == [{"model": model_id}], policy
    roles = policy["taskRoles"]
    assert len(roles) == 1, roles
    role = roles[0]
    assert "name" not in role and "instructions" not in role, role
    assert (role["whenToUse"], role["harnessId"], role["options"]["model"]) == (purpose, "codex", model_id), role

    open_tab()
    set_value("allow.harness", "codex", "select")
    ready("allow.restrict", lambda c: c["value"] is True)
    ready("allow.model." + model_id, lambda c: c["value"] is True)
    operate(ready("role.edit." + role["id"], lambda c: c["label"] == purpose)[1], "activate")
    ready("role.whenToUse", lambda c: c["value"] == purpose)
    ready("role.model", lambda c: c["value"] == model_id)
    reopened, _ = ready("role.thinking", lambda c: c["value"] == thinking_id)
    save(desktop.session.output / "orchestration-reopened.json", reopened)
    updated = "When a release candidate is ready"
    set_value("role.whenToUse", updated)
    close_and_wait(lambda moku: any(r["id"] == role["id"] and r["whenToUse"] == updated for r in moku.get("taskRoles", [])))
    open_tab()
    operate(ready("role.edit." + role["id"], lambda c: c["label"] == updated)[1], "activate")
    operate(ready("role.remove")[1], "activate")
    set_value("allow.restrict", False)
    cleared = close_and_wait(lambda moku: "codex" not in moku.get("modelAllowlists", {}) and not moku.get("taskRoles"))
    policy = cleared["settings"]["moku"]
    save(desktop.session.output / "orchestration-cleared.json",
         {"revision": cleared["settingsRevision"], "policy": policy})
    assert "codex" not in policy.get("modelAllowlists", {}) and not policy.get("taskRoles"), policy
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
