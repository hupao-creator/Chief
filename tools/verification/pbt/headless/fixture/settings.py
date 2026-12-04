"""Model the public settings snapshot, desired/applied split and independent revisions."""
from concurrent.futures import ThreadPoolExecutor
from copy import deepcopy
import json
import threading

from service import Rejected, equal


def profile(**fields):
    return {"useDefaultThreadSettings": False, "threadSettings": fields}


def choices(v):
    model = ["cedar", "maple"][v % 2]
    effort = ["medium", "low", "high", "medium"][v]
    return model, effort


def ordinary(v):
    model, effort = choices(v)
    codex = {"effort": effort, "sandbox": "read-only"} if v % 2 == 0 else {
        "thinking": {"mode": "effort", "effort": effort}, "sandboxPolicy": {"type": "readOnly", "networkAccess": False}}
    return {
        "agy": {"model": model},
        "claude": profile(model=model, effort=effort, permissionMode=["auto", "plan"][v % 2],
                          goalMode=bool(v % 2), allowedTools=["Read"], disallowedTools=["Write"]),
        "pi": profile(provider="local", model=model, thinkingLevel=effort),
        "opencode": profile(provider="local", model=model, variant=effort, agent="build", permissionMode="default"),
        "codex": profile(model=model, **codex, serviceTier=["default", "fast"][v % 2],
                         personality=["pragmatic", "friendly"][v % 2], summary=["none", "concise"][v % 2],
                         permissionMode="ask-for-approval", approvalPolicy="on-request",
                         approvalsReviewer="user"),
    }


def reject(operation, reason):
    try:
        operation()
    except Rejected as error:
        if reason.lower() not in str(error).lower():
            raise AssertionError(f"expected rejection containing {reason!r}, got {error}") from error
        return
    raise AssertionError(f"missing rejection: {reason}")


class Settings:
    def __init__(self, service):
        self.service = service
        state = service.state()
        self.saved, self.rev = state["settings"], state["settingsRevision"]
        self.applied = {p["key"]: p["enabled"] for p in state["plugins"]}
        self.steps = 0

    def observe(self):
        snapshot = self.service.state()
        equal((snapshot["settingsRevision"], snapshot["settings"]), (self.rev, self.saved), "profile snapshot")
        equal({p["key"]: p["enabled"] for p in snapshot["plugins"]}, self.applied, "running plugin catalog")

    def submit(self, draft, revision):
        return self.service.invoke("app:update-settings", {"expectedSettingsRevision": revision, "settings": draft})

    def commit(self, draft, *, expected=None):
        expected = draft if expected is None else expected
        old, rev = self.saved, self.rev
        version = rev + int(expected != old)
        result = self.submit(draft, rev)
        equal(result, {"status": "saved", "settings": expected, "settingsRevision": version}, "settings commit")
        self.saved, self.rev = expected, version
        if version != rev:
            equal(self.submit(old, rev), {**result, "status": "conflict"}, "stale full draft")
        self.observe()

    def race(self):
        drafts = [deepcopy(self.saved), deepcopy(self.saved)]
        for index, draft in enumerate(drafts):
            draft["moku"]["routingGuidance"] = f"竞争-{self.rev}-{index}"
        gate = threading.Barrier(2)
        def writer(draft):
            gate.wait(timeout=5)
            return self.submit(draft, self.rev)
        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(writer, drafts))
        equal(sorted(r["status"] for r in results), ["conflict", "saved"], "two writers at one revision")
        winner = next(i for i, r in enumerate(results) if r["status"] == "saved")
        self.rev += 1
        self.saved = drafts[winner]
        for result in results:
            equal((result["settings"], result["settingsRevision"]), (self.saved, self.rev), "race receipt")
        self.observe()
        # Rebase the loser's intent; the observable final value follows the retry.
        self.commit(drafts[1 - winner])

    def step(self, field, v):
        self.steps += 1
        draft = deepcopy(self.saved)
        moku = draft["moku"]
        model, effort = choices(v)
        if field == "invalid":
            moku["targetHarnessIds"] = ["claude", "claude"]
            reject(lambda: self.submit(draft, self.rev), "duplicate")
            self.observe()
            return
        if field == "race":
            self.race()
            return
        if field == "routing":
            moku.update(routingPreset=["balanced", "economy", "performance", "custom"][v],
                        routingGuidance=f"路由-{v}")
        elif field == "host":
            moku["hostHarnessPreference"] = ["claude", "codex"][v % 2]
        elif field == "targets":
            moku["targetHarnessIds"] = [["claude"], ["agy", "claude"], ["pi", "codex"], ["opencode"]][v]
        elif field == "ordinary":
            draft["harnesses"] = ordinary(v)
        elif field == "native-default":
            # Request the native-default gate without deleting the separate Chief profiles.
            draft["harnesses"] = {i: {"threadSettings": {}} for i in ("claude", "pi", "codex", "opencode")}
            draft["harnesses"]["agy"] = {}
        elif field == "chief":
            pinned = ordinary(v)
            moku["executionHarnesses"].update({i: pinned[i] for i in ("codex", "pi", "opencode")})
            moku["executionHarnesses"]["claude"] = profile(model=model, effort=effort, permissionMode="auto")
        elif field == "roles":
            moku["taskRoles"] = [{"id": "review", "name": "Review", "whenToUse": "Review " + model,
                                  "harnessId": "claude", "options": {"model": model,
                                  "thinking": {"mode": "effort", "effort": effort}}}]
        elif field == "allowlist":
            moku["modelAllowlists"] = {"claude": [] if v % 2 else [{"model": model}],
                                       "opencode": [{"provider": "local", "model": model}]}
        elif field in ("tag", "report"):
            row = next(p for p in draft["pluginSettings"] if p["id"] == field + ".settings")
            independent = {"harnessPreference": "claude", "harnesses": {
                "claude": profile(model=model, effort=effort, permissionMode="auto")}}
            row["value"] = ({"mode": "inherit", "independent": independent} if v % 2 else
                            {"mode": "override", **independent})
            if field == "report":
                row["value"]["enabled"] = v < 2
        elif field == "plugin":
            key = ["sidecard:conversation", "sidecard:iab", "harness:agy", "harness:pi"][v]
            draft["pluginEnabled"][key] = not draft["pluginEnabled"].get(key, True)
        elif field == "extension":
            draft["pluginEnabled"]["extension:report"] = bool(v)
        elif field == "context":
            draft["pluginEnabled"]["context:artificial-analysis"] = bool(v)
        elif field != "repeat":
            raise ValueError(field)
        self.commit(draft)

    def inherit(self, field):
        self.step(field, 0)
        draft = deepcopy(self.saved)
        row = next(p for p in draft["pluginSettings"] if p["id"] == field + ".settings")
        independent = {k: row["value"][k] for k in ("harnesses", "harnessPreference")}
        row["value"] = {"mode": "inherit", "enabled": False}
        expected = deepcopy(draft)
        value = next(p["value"] for p in expected["pluginSettings"] if p["id"] == row["id"])
        value["independent"] = independent
        if field == "tag":
            del value["enabled"]
        self.commit(draft, expected=expected)

    def reopen(self):
        epoch = self.service.connection["epoch"]
        self.service.stop()
        self.service.start()
        if self.service.connection["epoch"] == epoch:
            raise AssertionError("reopen retained the previous service epoch")
        self.applied.update(self.saved["pluginEnabled"])
        reject(lambda: self.service.invoke("state:load", epoch=epoch), "STALE_EPOCH")
        self.observe()

    def stop_with_voice_lease(self, control):
        # Hold a genuine relay stop RPC. /health stays available after Runtime
        # revocation, making the rejected save a witnessed shutdown action.
        with self.service.voice("drain") as answer:
            equal(answer, {"answer": "answer-drain"}, "shutdown call ready")
            self.service.begin_shutdown()
            control.wait("relay-stop", offer="drain")
            try:
                health, status = self.service.request("GET", "/health")
                try:
                    equal(json.loads(status.read())["status"], "stopping", "retiring service")
                finally:
                    health.close()
                stale = deepcopy(self.saved)
                stale["moku"]["routingGuidance"] = "must never persist"
                reject(lambda: self.submit(stale, self.rev), "SERVICE_STOPPING")
            finally:
                control.release("service-drain")


def follow(service, ident, marker):
    return service.invoke("thread:follow-up", {"threadId": ident, "input": {"parts": [{"kind": "text", "text": marker}]}})


def active_checks(service, model, selected, other, execution):
    before = service.thread(selected)
    equal(before["observation"]["latestExecution"]["executionId"], execution, "active ordinary execution")
    reject(lambda: model.submit({**model.saved, "moku": {**model.saved["moku"],
           "hostHarnessPreference": "codex"}}, model.rev), "finish active")
    reject(lambda: service.invoke("thread:update-settings", {"threadId": selected, "harnessId": "claude",
           "change": {"permissionMode": "plan"}, "expectedSettingsRevision": before["settingsRevision"]}), "active execution")
    model.observe()
    equal(service.thread(other)["settingsRevision"], 0, "sibling settings revision")


def exercise(service, control, plan, threads):
    s = Settings(service)
    v = plan["variant"]
    control.wait("cold-probe")
    s.step("routing", v)
    control.release("first-probe")
    control.wait("probe-released")
    # The desired context switch is exercised while the no-network context
    # remains unloaded. The applied catalog is checked after every save.
    s.step("context", 1)
    s.step("context", 0)
    # Each trace visits every settings family even when Rapid shrinks the random suffix.
    for field in ("host", "routing", "targets", "ordinary", "chief", "roles", "allowlist",
                  "tag", "report", "plugin", "native-default", "ordinary", "race", "invalid"):
        s.step(field, 1 if field == "host" else v)
    s.step("host", 0)
    for role in ("tag", "report"):
        s.inherit(role)
    for action in plan["before"]:
        s.step(action["field"], action["value"])
    selected, other = threads[::(-1 if plan["thread"] else 1)]
    for ident in threads:
        row = service.thread(ident)
        equal((row["directoryTag"], row["directoryScope"]), ("project", str(service.root / ident / "project")),
              "distinct scope for each same-named directory")
    initial = {row["id"]: row["settingsRevision"] for row in service.state()["threads"] if row["id"] in threads}
    for index, ident in enumerate((selected, other)):
        marker = "PBT-INPUT-" + ["FIRST", "SECOND"][index]
        receipt = follow(service, ident, marker)
        peer = control.wait("input", marker=marker, cwd=str(service.root / ident / "project"))
        execution = service.execution(ident, "running")
        equal(receipt["executionId"], execution, "native and public execution admission")
        original = ("cedar", "medium") if ident == threads[0] else ("maple", "high")
        equal((peer["model"], peer["effort"]), original, "ordinary thread retained its saved settings")
        if index == 0:
            active_checks(service, s, selected, other, execution)
            s.step("allowlist", 1)
            presentation = service.invoke("harness:settings-presentation", {"scope": "thread", "threadId": ident})
            equal([row["value"] for row in presentation["value"]["models"]], [original[0]],
                  "empty allowlist retains only the existing model in the thread editor")
            for action in plan["active"]:
                s.step(action["field"], action["value"])
                equal(service.execution(selected, "running"), execution, "settings retained active execution")
        control.release(marker)
        equal(service.execution(ident, "completed"), execution, "terminal attribution")
    s.step("extension", 0)
    s.reopen()
    for action in plan["after"]:
        s.step(action["field"], action["value"])
    s.step("extension", 1)
    s.stop_with_voice_lease(control)
    s.reopen()
    for ident in threads:
        equal(service.thread(ident)["settingsRevision"], initial[ident], "thread CAS across restart")
    print(f"settings steps={s.steps} ordinaryExecutions=2 reopens=2")


def idle_thread(service, control, plan, threads):
    owner, sibling = threads[::(-1 if plan["thread"] else 1)]
    s = Settings(service)
    if plan["explicit"]:
        s.step("ordinary", 2)
        marker = "PBT-INPUT-SETTLED"
        receipt = follow(service, owner, marker)
        control.wait("input", marker=marker, cwd=str(service.root / owner / "project"))
        equal(service.execution(owner, "running"), receipt["executionId"], "established thread")
        control.release(marker)
        equal(service.execution(owner, "completed"), receipt["executionId"], "settled before editing")
    def update(ident, mode, rev):
        return service.invoke("thread:update-settings", {"threadId": ident, "harnessId": "claude",
                              "expectedSettingsRevision": rev, "change": {"permissionMode": mode}})
    # Capture each independent settings slot via the public CAS conflict receipt.
    initial = update(owner, "plan", 100)
    equal((initial["status"], initial["settingsRevision"]), ("conflict", 0), "idle owner baseline")
    sibling_before = update(sibling, "plan", 100)
    current, revision = initial["settings"], 0
    for mode in plan["modes"]:
        wanted = {**current, "permissionMode": mode}
        try:
            receipt = update(owner, mode, revision)
        except Rejected:
            equal(update(owner, mode, 100), {"status": "conflict", "settingsRevision": revision,
                  "settings": current}, "rejected valid edit changed the owner")
            equal(update(sibling, mode, 100), sibling_before, "rejected edit changed the sibling")
            s.observe()
            raise
        revision += int(wanted != current)
        equal(receipt, {"status": "saved", "settingsRevision": revision, "settings": wanted}, "idle edit")
        equal(update(sibling, mode, 100), sibling_before, "sibling CAS during edit")
        s.observe()
        current = wanted
    s.reopen()
    equal(update(owner, "plan", 100), {"status": "conflict", "settingsRevision": revision,
          "settings": current}, "reopened thread settings")
    equal(update(sibling, "plan", 100), sibling_before, "reopened sibling settings")
    follow(service, owner, "PBT-INPUT-EDITED")
    observation = control.wait("input", marker="PBT-INPUT-EDITED", cwd=str(service.root / owner / "project"))
    equal(observation["permission"], current["permissionMode"], "next execution received saved permission")
    control.release("PBT-INPUT-EDITED")
    service.execution(owner, "completed")
    untouched = sibling_before["settings"]
    equal(update(sibling, untouched["permissionMode"], 0),
          {"status": "saved", "settingsRevision": 0, "settings": untouched}, "repeat on original Thread encoding")
    if plan["explicit"]:
        s.step("ordinary", 1)
    inherited = {**current, "permissionMode": "plan" if plan["explicit"] else "auto"}
    reset_revision = revision + int(current != inherited)
    reset = {"status": "saved", "settingsRevision": reset_revision, "settings": inherited}
    equal(update(owner, None, revision), reset, "reset to this Harness's current Thread defaults")
    equal(update(owner, None, reset_revision), reset, "repeated reset")
    s.observe()
    print(f"idle edits={len(plan['modes'])} reopens=1")


def captured_save(service, plan):
    before = Settings(service)
    equal(before.saved["moku"]["executionHarnesses"], {}, "cold execution profiles")
    for _ in range(plan["reads"]):
        presentation = service.invoke("harness:settings-presentation", {"scope": "global",
                                      "harnessId": "claude", "executionOwner": "moku"})
        if error := presentation.get("executionSnapshotError"):
            raise AssertionError(f"native profile was not captured: {error}")
    captured = Settings(service)
    expected = deepcopy(before.saved)
    expected["moku"]["executionHarnesses"]["claude"] = profile(model="cedar", effort="medium", permissionMode="auto")
    equal((captured.rev, captured.saved), (before.rev + 1, expected), "only the missing native profile was captured")
    if plan["reopen"]:
        captured.reopen()
    draft = deepcopy(captured.saved)
    if plan["reverseKeys"]:
        draft["moku"] = dict(reversed(draft["moku"].items()))
    receipt = captured.submit(draft, captured.rev)
    equal((receipt["status"], receipt["settings"]), ("saved", captured.saved), "unchanged public draft")
    durable = Settings(service)
    equal((durable.rev, durable.saved), (receipt["settingsRevision"], captured.saved), "durable save receipt")
    if durable.rev != captured.rev:
        # Check if a real concurrent editor with the formerly current version was displaced.
        competing = deepcopy(draft)
        competing["moku"]["routingGuidance"] = "another editor"
        other = captured.submit(competing, captured.rev)
        raise AssertionError(f"unchanged captured settings advanced revision {captured.rev} -> {durable.rev}; "
                             f"another editor at {captured.rev} received {other['status']}")
    competing = deepcopy(draft)
    competing["moku"]["routingGuidance"] = "another editor"
    captured.commit(competing)
    print(f"capture reads={plan['reads']} repeatedSaves=1")
