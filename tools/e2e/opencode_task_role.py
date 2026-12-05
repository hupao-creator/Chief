#!/usr/bin/env python3
"""Replay OpenCode task-role selection and dispatch in a disposable workspace."""
import argparse
from contextlib import ExitStack
import json
from pathlib import Path
import sys
import threading
import uuid

from run import (
    Desktop, DesktopLease, ROOT, Session, completed, performance_lease, save,
    sha256, source_identity, validate, wait_for,
)

sys.path.insert(0, str(ROOT / "tools/e2e/global-voice"))
from model_peer import model_peer


MODEL = "voice-replay"
FIRST = "voice-fixture"
SECOND = "second-fixture"


def options(provider, effort):
    return {"provider": provider, "model": MODEL, "variant": effort,
            "thinking": {"mode": "effort", "effort": effort}}


def journey(desktop, captures):
    session = desktop.session
    runtime = session.runtime
    evidence = {}

    def controls(state):
        return {c["id"].removeprefix("orchestration."): c for c in state.get("settings", {}).get("controls", [])
                if c["id"].startswith("orchestration.")}

    def ready(key):
        state = desktop.stable(lambda s: key in controls(s) and not controls(s)[key]["pending"])
        return controls(state)[key]

    def operate(key, operation="activate", value=None):
        control = ready(key)
        assert control["enabled"], control
        desktop.request({"name": "settings.control", "controlId": control["id"], "handle": control["handle"],
                         "operation": operation, "value": value})

    def open_tab():
        desktop.request({"name": "settings.open"})
        desktop.stable(lambda s: s["page"] == "settings" and "orchestration" in s["settingsSections"])
        desktop.request({"name": "settings.select", "section": "orchestration"})
        ready("role.add")

    def save_and_close(matches):
        revision = runtime.state()["settingsRevision"]
        desktop.request({"name": "settings.close"})
        desktop.stable(lambda s: s["page"] == "overview")
        state = wait_for(runtime.state, lambda s: s["settingsRevision"] > revision and
                         matches(s["settings"]["moku"]["taskRoles"]), 30)
        return state["settings"]["moku"]["taskRoles"]

    def check_picker(provider, selected=""):
        state = desktop.stable(lambda s: (model := controls(s).get("role.model")) and
                               model["value"] == selected and not model["pending"])
        fields = controls(state)
        models = fields["role.model"]
        assert fields["role.provider"]["value"] == provider
        assert {o["id"] for o in models["options"] if o["enabled"]} == (
            {f"{provider}/{MODEL}", f"{provider}/only-{provider}"} if provider else set()), models
        assert ("role.step.2" in fields) == bool(selected), fields
        return models

    # Save a role in the existing wire format before opening its editor.
    state = runtime.state()
    settings = state["settings"]
    settings["moku"]["targetHarnessIds"].append("opencode")
    old = {"id": str(uuid.uuid4()), "name": "Stored OpenCode role", "whenToUse": "Review a change",
           "harnessId": "opencode", "options": options(FIRST, "high")}
    settings["moku"]["taskRoles"] = [old]
    assert runtime.invoke("app:update-settings", [
        {"settings": settings, "expectedSettingsRevision": state["settingsRevision"]}])["status"] == "saved"

    open_tab()
    operate("role.add")
    operate("role.harness.codex")
    assert "role.provider" not in controls(desktop.stable(lambda s: "role.model" in controls(s)))
    operate("role.back")
    operate("role.harness.opencode")
    desktop.stable(lambda s: {FIRST, SECOND}.issubset(
        o["id"] for o in controls(s).get("role.provider", {}).get("options", [])))
    evidence["newRole"] = check_picker("")
    operate("role.provider", "select", FIRST)
    check_picker(FIRST)
    operate("role.model", "select", f"{FIRST}/{MODEL}")
    check_picker(FIRST, f"{FIRST}/{MODEL}")
    operate("role.thinking", "select", "low")
    operate("role.next")
    operate("role.whenToUse", "set", "Check a release")
    release = threading.Event()
    release.set()
    session.peer.role_responses.append(("success", release))
    operate("role.finish")
    desktop.stable(lambda s: sum(k.startswith("role.edit.") for k in controls(s)) == 2)
    roles = save_and_close(lambda roles: len(roles) == 2)
    new, = (role for role in roles if role["id"] != old["id"])
    assert new["options"] == options(FIRST, "low"), new["options"]

    open_tab()
    operate("role.edit." + old["id"])
    operate("role.back")
    evidence["oldRole"] = check_picker(FIRST, f"{FIRST}/{MODEL}")
    assert ready("role.thinking")["value"] == "high"
    operate("role.provider", "select", SECOND)
    evidence["providerChanged"] = check_picker(SECOND)
    assert "role.thinking" not in controls(desktop.stable())
    operate("role.model", "select", f"{SECOND}/{MODEL}")
    check_picker(SECOND, f"{SECOND}/{MODEL}")
    operate("role.thinking", "select", "medium")
    operate("role.next")
    operate("role.finish")
    roles = save_and_close(lambda roles: any(r["id"] == old["id"] and
                                             r["options"]["provider"] == SECOND for r in roles))
    edited, = (r for r in roles if r["id"] == old["id"])
    assert edited["options"] == options(SECOND, "medium"), edited["options"]
    assert edited["name"] == old["name"], edited
    evidence["savedRoles"] = roles

    open_tab()
    operate("role.edit." + old["id"])
    operate("role.back")
    evidence["reopened"] = check_picker(SECOND, f"{SECOND}/{MODEL}")
    assert ready("role.thinking")["value"] == "medium"
    operate("role.cancel")
    desktop.request({"name": "settings.close"})
    desktop.stable(lambda s: s["page"] == "overview")

    # The external Coordinator peer selects only the role ID. Runtime must
    # supply the saved provider and model to the real OpenCode CLI.
    marker = "role-route-" + session.nonce
    session.peer.creation_arguments = lambda _: {"prompt": marker, "worktree": False, "roleId": old["id"]}
    runtime.invoke("moku:submit", [{"input": {"parts": [{"kind": "text", "text": "BENCHMARK CREATE " + marker}]}}])
    receipts = wait_for(lambda: session.peer.receipts, lambda r: "bench_create_01" in r, 60)
    created = receipts["bench_create_01"]
    completed(session, created["threadId"], created["executionId"])
    observed = {provider: [r["model"] for r in requests if marker in json.dumps(r.get("messages", []))]
                for provider, requests in captures.items()}
    assert observed[FIRST] == [] and observed[SECOND] and set(observed[SECOND]) == {MODEL}, observed
    evidence["dispatch"] = {"receipt": created, "modelsByEndpoint": observed}
    save(session.output / "openCode-task-role.json", evidence)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("app", "runtime", "output", "desktop-lease"):
        parser.add_argument("--" + arg, type=Path, required=True)
    parser.add_argument("--desktop-owner", required=True)
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(mode=0o700, parents=True)
    runtime, app = args.runtime.resolve(), args.app.resolve()
    source = source_identity()
    peer_path = "tools/e2e/global-voice/model_peer.py"
    source["files"][peer_path] = sha256(ROOT / peer_path)
    save(output / "source.json", source)
    save(output / "artifacts.json", {"runtime": validate(runtime), "app": validate(app)})
    with performance_lease(), ExitStack() as stack:
        lease = DesktopLease(args.desktop_lease, args.desktop_owner)
        stack.callback(lease.close)
        save(output / "desktop-lease.json", lease.acquire())
        session = Session(runtime, output, uuid.uuid4().hex, lambda *_args, **_fields: None)
        captures = {FIRST: [], SECOND: []}
        config = {"model": f"{FIRST}/{MODEL}", "provider": {}}
        for provider, requests in captures.items():
            env, _ = stack.enter_context(model_peer(session.root, "opencode", requests.append))
            entry = json.loads(env["OPENCODE_CONFIG_CONTENT"])["provider"][FIRST]
            entry["models"]["only-" + provider] = {**entry["models"][MODEL], "name": provider + " only"}
            config["provider"][provider] = entry
        try:
            session.prepare()
            session.env.update(SHELL="/bin/sh", OPENCODE_CONFIG_CONTENT=json.dumps(config),
                               OPENCODE_DISABLE_AUTOUPDATE="true", OPENCODE_DISABLE_MODELS_FETCH="true")
            session.start()
            session.configure()
            runtime_api = session.runtime
            state = runtime_api.state()
            settings = state["settings"]
            settings["pluginEnabled"]["harness:opencode"] = True
            assert runtime_api.invoke("app:update-settings", [
                {"settings": settings, "expectedSettingsRevision": state["settingsRevision"]}])["status"] == "saved"
            presentation = runtime_api.invoke("harness:settings-presentation", [{"scope": "global", "harnessId": "opencode",
                "executionOwner": "moku"}])
            save(output / "openCode-presentation.json", presentation)
            session.app = session.spawn([app, "--runtime", runtime, "--data-dir", session.profile,
                "--automation-socket", session.root / "ui.sock", "--benchmark-scenario", "overview"], "app")
            wait_for(lambda: (session.root / "ui.sock").exists(), bool, 40)
            desktop = Desktop(session)
            try:
                desktop.stable(lambda s: s["page"] == "overview" and s["runtimeAvailable"])
                journey(desktop, captures)
            finally:
                desktop.close()
        finally:
            cleanup = session.close()
            save(output / "cleanup.json", cleanup)
        assert cleanup["ok"], cleanup
    print(output / "openCode-task-role.json")


if __name__ == "__main__":
    main()
