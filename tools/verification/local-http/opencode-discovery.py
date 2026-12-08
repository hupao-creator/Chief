"""Measure OpenCode catalog reads through the Chief Runtime with disposable native configuration."""
import argparse
from collections import Counter
from contextlib import ExitStack, contextmanager
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

from run import Client, wait_for

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "e2e/global-voice"))
from model_peer import model_peer
from benchmarks.gate.runner import lease

BINDINGS = {"defaults": {}, "chief": {"executionOwner": "moku"},
            "report": {"applicationSettings": "report.settings", "previewIndependent": True},
            "tag": {"applicationSettings": "tag.settings", "previewIndependent": True}}
RELATIVE = {"defaults": ".", "chief": "moku-workspace",
            "report": "plugins/report/report.agent", "tag": "plugins/tag/tag.agent"}


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def native_activity(log, session_id):
    """Group native events by run, retaining the log offset of each service start."""
    events = ("cli starting", "watcher started", "watcher stopped", "location services booted", "mcp transport error")
    runs = {}
    with log.open("rb") as stream:
        offset = 0
        for raw in stream:
            start = offset
            offset += len(raw)
            text = raw.decode(errors="replace")
            has_session = session_id and session_id in text
            if not has_session and not any(event in text for event in events):
                continue
            fields = dict(token.split("=", 1) for token in shlex.split(text) if "=" in token)
            key = fields["run"]
            row = runs.setdefault(key, {"run": key, "events": Counter(), "start": start})
            message = fields.get("message")
            if message == "cli starting":
                row["command"] = json.loads(fields["args"])[0]
            if message == "location services booted":
                row["directory"] = fields.get("directory")
            if has_session:
                row["matchedToolSession"] = True
            if message in ("cli starting", "watcher started", "watcher stopped", "mcp transport error"):
                row["events"][message] += 1
    return list(runs.values())


def marker(directory, label):
    directory.mkdir(parents=True, exist_ok=True)
    # Include a Git worktree root so the native watcher control also exercises .git/HEAD.
    if not (directory / ".git").exists():
        subprocess.run(["/usr/bin/git", "init", "--template=", "-q", directory], check=True,
                       env={"PATH": "/usr/bin:/bin", "HOME": str(directory), "GIT_CONFIG_NOSYSTEM": "1",
                            "GIT_CONFIG_GLOBAL": "/dev/null"})
    (directory / "opencode.json").write_text(json.dumps(
        {"provider": {"catalog-replay": {"npm": "@ai-sdk/openai-compatible", "name": "Catalog fixture",
          "options": {"baseURL": "http://127.0.0.1:9/v1", "apiKey": "test-only"},
          "models": {"marker": {"name": label + " {env:PWD}", "tool_call": True, "limit": {"context": 128000, "output": 2048}}}}}}))


def exercise_session(client, profile):
    state = client.invoke("control", "state:load")
    settings = state["settings"]
    settings["moku"]["hostHarnessPreference"] = "opencode"
    settings["moku"]["executionHarnesses"]["opencode"] = profile
    settings["moku"]["routingPreset"] = "custom"
    sentence = "The local replay reached the ordinary session."
    settings["moku"]["routingGuidance"] = (
        "When asked for the workspace verification sentence, use the talk tool. "
        f"Use this exact English sentence once: {sentence}")
    for entry in settings["pluginSettings"]:
        if entry["id"] == "report.settings":
            entry["value"]["enabled"] = False
    saved = client.invoke("control", "app:update-settings", {"settings": settings,
                           "expectedSettingsRevision": state["settingsRevision"]})
    if saved["status"] != "saved":
        raise ValueError("Could not select the replay's ordinary OpenCode session")
    client.invoke("control", "moku:submit", {"input": {"parts": [{"kind": "text", "text":
                  "Give me the workspace verification sentence."}]}})
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        value = client.invoke("control", "state:load")
        for thread in value["threads"]:
            if not thread.get("moku") or thread["harnessId"] != "opencode":
                continue
            for row in thread.get("transcript", []):
                if (row.get("name") == "talk" and row.get("arguments", {}).get("text") == sentence
                        and row.get("result", {}).get("ok")):
                    return {"executionId": row["executionId"], "nativeSessionId": thread["sessionState"]["nativeSessionId"]}
        time.sleep(.15)
    raise TimeoutError("The ordinary OpenCode execution did not return the injected talk tool receipt")


def summarize_native(log, workspace, samples, expect_enabled):
    session = next((s.get("toolReceipt", {}).get("nativeSessionId") for s in samples if s["phase"] == "ordinary-session"), None)
    for row in native_activity(log, session):
        if row.get("command") != "serve":
            continue
        matching = [sample for sample in samples if sample["start"] <= row["start"]]
        if not matching:
            continue
        row.pop("start")
        if row.get("directory"):
            row["directory"] = str(Path(row["directory"]).relative_to(workspace))
        matching[-1]["native"].append(row)
    for sample in samples:
        rows = sample["native"]
        totals = {key: sum(row["events"][key] for row in rows)
                  for key in ("watcher started", "watcher stopped", "mcp transport error")}
        sample.update(serve=len(rows), totals=totals)
        if sample["phase"] == "cold":
            missing = set(RELATIVE.values()) - {row.get("directory") for row in rows}
            if missing:
                raise ValueError(f"{sample['phase']} missing native reads in {sorted(missing)}")
        directories = [row.get("directory") for row in rows]
        if sample["phase"] == "warm" and rows:
            raise ValueError(f"Warm catalogs started additional servers: {directories}")
        if sample["phase"] == "tag-configuration-change" and directories != [RELATIVE["tag"]]:
            raise ValueError(f"The Tag configuration edit started unrelated servers: {directories}")
        if sample["phase"] in ("explicit-refresh", "five-minute-expiry") and sorted(directories) != sorted(RELATIVE.values()):
            raise ValueError(f"Expected one server per catalog in {sample['phase']}: {directories}")
        if sample["phase"] == "ordinary-session":
            sessions = [row for row in rows if row.get("matchedToolSession")]
            if len(sessions) != 1 or not sessions[0]["events"]["watcher started"]:
                raise ValueError("Expected native watcher activity on the run that delivered the talk receipt")
        elif any(bool(row["events"]["watcher started"]) != expect_enabled for row in rows):
            raise ValueError(f"Unexpected native watcher state in {sample['phase']}: {totals}")
        if totals["watcher started"] != totals["watcher stopped"]:
            raise ValueError(f"Unbalanced native watcher lifecycle in {sample['phase']}: {totals}")


@contextmanager
def host_lease():
    with ExitStack() as locks:
        try:
            locks.enter_context(lease())
        except RuntimeError as error:
            if not isinstance(error.__cause__, BlockingIOError):
                raise
            # Queue on the same persistent inode as the benchmark campaign.
            lock = Path(tempfile.gettempdir()) / f"mokusei-performance-{os.getuid()}.lock"
            stream = locks.enter_context(lock.open("a"))
            fcntl.flock(stream, fcntl.LOCK_EX)
        yield


def run(args, root, summary, model_environment, profile_settings, locks):
    profile = root / "profile"
    profile_id = hashlib.sha256(os.fsencode(profile)).hexdigest()
    home = root / "home"
    workspace = home / ".Chief" / "profiles" / profile_id / "runtime-workspace"
    env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "OPENCODE_TEST_HOME": str(home),
           "PATH": f"{root}/bin:/usr/bin:/bin", "SHELL": str(root / "bin/login-env"),
           "TMPDIR": str(root / "tmp"), "OPENCODE_DB": ":memory:", "OPENCODE_DISABLE_MODELS_FETCH": "1",
           "OPENCODE_DISABLE_AUTOUPDATE": "1"}
    for xdg in ("CONFIG", "DATA", "CACHE", "STATE"):
        env[f"XDG_{xdg}_HOME"] = str(home / xdg.lower())
    for path in (root / "bin", root / "tmp", home):
        path.mkdir(mode=0o700)
    (root / "bin/opencode").symlink_to(args.opencode)
    shell = root / "bin/login-env"
    shell.write_text("#!/bin/sh\nexec /usr/bin/env -0\n")
    shell.chmod(0o700)
    env.update(model_environment)
    sandbox = root / "sandbox.sb"
    sandbox.write_text(f'''(version 1)
(allow default)
(deny network*)
(allow network-inbound (local ip "localhost:*"))
(allow network-bind (local ip "localhost:*"))
(allow network-outbound (remote ip "localhost:*"))
(deny file-write*)
(allow file-write* (subpath "{root}") (literal "/dev/null"))
''')
    expected = {role: f"catalog-{role}" for role in BINDINGS}
    for role in BINDINGS:
        marker(workspace / RELATIVE[role], expected[role])
    native_log = Path(env["XDG_DATA_HOME"]) / "opencode/log/opencode.log"
    summary["sandbox"] = sandbox.read_text().replace(str(root), "<temporary directory>")
    with (args.output / "runtime.stderr").open("w") as errors:
        proc = subprocess.Popen(["/usr/bin/sandbox-exec", "-f", sandbox,
                                 args.binary, "serve", "--data-dir", profile],
                                env=env, cwd=root, stdout=subprocess.DEVNULL, stderr=errors)
        try:
            connection = profile / "runtime/connection.json"
            wait_for(lambda: connection.exists() or proc.poll() is not None)
            if proc.poll() is not None:
                raise ValueError(f"Runtime exited during startup ({proc.returncode})")
            credentials = json.loads(connection.read_text())
            if credentials["pid"] != proc.pid or Path(credentials["dataDir"]) != profile:
                raise ValueError("Unexpected Runtime instance")
            client = Client(credentials, lambda **fields: None)

            def sample(phase, roles, refresh=False):
                byte_start = native_log.stat().st_size if native_log.exists() else 0
                result = {"phase": phase, "catalogs": {}, "native": [], "start": byte_start}
                summary["samples"].append(result)
                try:
                    for role in roles:
                        response = client.invoke(role, "harness:settings-presentation", {
                            "scope": "global", "harnessId": "opencode", "refresh": refresh, **BINDINGS[role]})
                        value = response["value"]
                        name = next((m["name"] for m in value.get("models", [])
                                     if (m["provider"], m["id"]) == ("catalog-replay", "marker")), None)
                        models = {(m["provider"], m["id"]) for m in value.get("models", [])}
                        result["catalogs"][role] = {"modelName": name, "cli": value.get("cli", {}).get("status"),
                                                    "nativeVersion": value.get("cli", {}).get("version"),
                                                    "fixtureModel": ("voice-fixture", "voice-replay") in models, "modelCount": len(models),
                                                    "executionError": response.get("executionSnapshotError")}
                        expected_name = f"{expected[role]} {workspace / RELATIVE[role]}"
                        if (name != expected_name or ("voice-fixture", "voice-replay") not in models
                                or value.get("cli", {}).get("status") != "ready" or response.get("executionSnapshotError")):
                            raise ValueError(f"{role} catalog mismatch: {result['catalogs'][role]}, {value.get('cli')}")
                finally:
                    print(phase, json.dumps(result["catalogs"]), flush=True)

            sample("cold", BINDINGS)
            sample("warm", BINDINGS)
            expected["tag"] = "catalog-tag-after-edit"
            marker(workspace / RELATIVE["tag"], expected["tag"])
            sample("tag-configuration-change", BINDINGS)
            sample("explicit-refresh", BINDINGS, refresh=True)
            if args.expiry:
                # The steady-state desktop profile has no headless discovery timer. Leave
                # the shared host free while this isolated Runtime's actual TTL elapses.
                summary["samples"].append({"phase": "idle-before-expiry", "native": [],
                                           "start": native_log.stat().st_size})
                locks.close()
                start = time.monotonic()
                time.sleep(301)
                locks.enter_context(host_lease())
                summary["expiryWaitSeconds"] = time.monotonic() - start
                sample("five-minute-expiry", BINDINGS)
            summary["samples"].append({"phase": "ordinary-session", "native": [],
                                       "start": native_log.stat().st_size})
            summary["samples"][-1]["toolReceipt"] = exercise_session(client, profile_settings)
        finally:
            if proc.poll() is None:
                proc.terminate()
                if proc.wait(timeout=45) != 0:
                    raise RuntimeError("Runtime failed to stop cleanly")
            if native_log.is_file():
                shutil.copyfile(native_log, args.output / "opencode.log")
                if sys.exc_info()[0] is None:
                    summarize_native(native_log, workspace, summary["samples"], args.expect_observation_watchers == "on")
            elif sys.exc_info()[0] is None:
                raise ValueError("Missing isolated OpenCode native log")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", required=True, type=lambda p: Path(p).resolve(strict=True))
    parser.add_argument("--opencode", required=True, type=lambda p: Path(p).resolve(strict=True))
    parser.add_argument("--output", required=True, type=lambda p: Path(p).resolve())
    parser.add_argument("--expect-observation-watchers", required=True, choices=("on", "off"))
    parser.add_argument("--expiry", action="store_true", help="also test after the production five-minute TTL")
    args = parser.parse_args()
    args.output.mkdir(mode=0o700, parents=True, exist_ok=False)
    summary = {"binarySHA256": digest(args.binary), "cliSHA256": digest(args.opencode),
               "probeSHA256": digest(Path(__file__)), "platform": platform.platform(),
               "build": subprocess.check_output(["go", "version", "-m", args.binary], text=True),
               "status": "failed", "samples": []}
    try:
        with ExitStack() as resources:
            locks = resources.enter_context(ExitStack())
            locks.enter_context(host_lease())
            tmp = resources.enter_context(tempfile.TemporaryDirectory(prefix="oc-r-", dir="/private/tmp"))
            model_env, profile = resources.enter_context(model_peer(Path(tmp), "opencode"))
            run(args, Path(tmp), summary, model_env, profile, locks)
        summary["status"] = "passed"
    except Exception as error:
        summary["error"] = str(error)
        raise
    finally:
        (args.output / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")


if __name__ == "__main__":
    main()
