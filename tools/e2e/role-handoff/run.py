"""Switch Chief across installed CLIs using synthetic input and loopback-only models."""
import argparse
from contextlib import ExitStack, closing, contextmanager
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import re
from pathlib import Path
import shutil
import shlex
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import uuid

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools/benchmarks"))
sys.path.insert(0, str(ROOT / "tools/e2e/global-voice"))
from adapter import Runtime, wait_for
from gate.runner import lease
from model_peer import model_peer
from provider import Provider


class Responses(Provider):
    def __init__(self, directory, captures):
        self.captures = captures
        super().__init__(directory, 0)

    def respond(self, request):
        self.captures.append(request)
        self.request_count += 1
        return self.response_events("Recorded.", None)


@contextmanager
def messages_peer(captures):
    """Minimal Anthropic Messages stream for the installed Claude CLI."""
    class Endpoint(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if self.path.split("?")[0] == "/v1/messages/count_tokens":
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(b'{"input_tokens":32}')
                return
            if self.path.split("?")[0] != "/v1/messages":
                self.send_error(404)
                return
            captures.append(request)
            message = {"id": "msg_" + uuid.uuid4().hex, "type": "message", "role": "assistant",
                       "model": request["model"], "content": [], "stop_reason": None,
                       "stop_sequence": None, "usage": {"input_tokens": 32, "output_tokens": 0}}
            frames = [
                {"type": "message_start", "message": message},
                {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}},
                {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "Recorded."}},
                {"type": "content_block_stop", "index": 0},
                {"type": "message_delta", "delta": {"stop_reason": "end_turn", "stop_sequence": None}, "usage": {"output_tokens": 2}},
                {"type": "message_stop"},
            ]
            data = "".join(f"event: {frame['type']}\ndata: {json.dumps(frame)}\n\n" for frame in frames).encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    with ThreadingHTTPServer(("127.0.0.1", 0), Endpoint) as server:
        worker = threading.Thread(target=server.serve_forever)
        worker.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}"
        finally:
            server.shutdown()
            worker.join()


def channels(request):
    messages = request.get("messages", request.get("input", []))
    users = [item.get("content") for item in messages if item.get("role") == "user"]
    instructions = [request.get("instructions"), request.get("system"), request.get("tools")]
    instructions.extend(item.get("content") for item in messages if item.get("role") in ("system", "developer"))
    return json.dumps(users, ensure_ascii=False), json.dumps(instructions, ensure_ascii=False)


def delivery_receipt(profile, owner):
    # This receipt is private to Runtime. Check it independently of the provider
    # capture before switching away and retiring this owner.
    path = profile / "chief-go-state-v1/state.sqlite"
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        row = db.execute("SELECT body FROM records WHERE key=?", ("role-continuity:" + owner,)).fetchone()
        return json.loads(row[0]) if row else {}


def replay(binary, root, result, stack):
    captures = {h: [] for h in ("codex", "claude", "pi", "opencode")}
    responses = Responses(root, captures["codex"])
    stack.callback(responses.close)
    anthropic = stack.enter_context(messages_peer(captures["claude"]))
    native, home, scratch = (root / name for name in ("codex", "home", "tmp"))
    for directory in (native, home, scratch):
        directory.mkdir()
    (native / "config.toml").write_text(f'''model_provider = "fixture"
cli_auth_credentials_store = "file"
check_for_update_on_startup = false
[model_providers.fixture]
name = "Local replay"
base_url = "{responses.url}/v1"
wire_api = "responses"
env_key = "FIXTURE_KEY"
requires_openai_auth = false
supports_websockets = false
''')
    env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(scratch), "PATH": os.environ["PATH"],
           "SHELL": "/bin/sh", "CODEX_HOME": str(native), "CODEX_SQLITE_HOME": str(native),
           "FIXTURE_KEY": "fixture-only", "ANTHROPIC_API_KEY": "fixture-only", "ANTHROPIC_BASE_URL": anthropic, "ANTHROPIC_MODEL": "claude-sonnet-4-6",
           "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1",
           "OPENCODE_DISABLE_AUTOUPDATE": "true", "OPENCODE_DISABLE_MODELS_FETCH": "true"}
    profiles = {}
    other_route = {h: [] for h in ("pi", "opencode")}
    for h in ("pi", "opencode"):
        environment, selection = stack.enter_context(model_peer(root / h, h, captures[h].append))
        other_env, _ = stack.enter_context(model_peer(root / ("other-" + h), h, other_route[h].append))
        if h == "pi":
            first = root / h / "models.json"
            config = json.loads(first.read_text())
            source = json.loads((root / ("other-" + h) / "models.json").read_text())
            config["providers"]["other-fixture"] = source["providers"]["voice-fixture"]
            first.write_text(json.dumps(config))
        else:
            config = json.loads(environment["OPENCODE_CONFIG_CONTENT"])
            source = json.loads(other_env["OPENCODE_CONFIG_CONTENT"])
            config["provider"]["other-fixture"] = source["provider"]["voice-fixture"]
            environment["OPENCODE_CONFIG_CONTENT"] = json.dumps(config)
        env.update(environment)
        if selection is not None:
            profiles[h] = selection
    sandbox = root / "loopback.sb"
    sandbox.write_text(f'''(version 1)
(allow default)
(deny network*)
(allow network-bind (local ip "localhost:*"))
(allow network-inbound (local ip "localhost:*"))
(allow network-outbound (remote ip "localhost:*"))
(deny file-write*)
(allow file-write* (subpath "{root}") (literal "/dev/null"))
''')
    # The Runtime must inspect and retire its own process groups. Apply the
    # loopback sandbox to the native CLIs, as in the system property.
    wrappers = root / "bin"
    wrappers.mkdir()
    result["executables"] = {}
    for name in captures:
        resolved = shutil.which(name)
        if resolved is None:
            raise RuntimeError(f"missing native CLI: {name}")
        wrapper = wrappers / name
        wrapper.write_text("#!/bin/sh\nexec /usr/bin/sandbox-exec -f " + shlex.quote(str(sandbox))
                           + " " + shlex.quote(resolved) + ' "$@"\n')
        wrapper.chmod(0o700)
        result["executables"][name] = {"path": str(Path(resolved).resolve()),
                                       "version": subprocess.check_output([wrapper, "--version"], cwd=root, env=env,
                                                                         text=True, timeout=10).strip()}
    env["PATH"] = str(wrappers) + ":" + env["PATH"]
    shell = root / "login-shell"
    shell_input, shell_seen = root / "prompt-session", root / "observed-prompt-session"
    shell_input.write_text("initial")
    shell.write_text(f'''#!/bin/sh
if [ "$1" = "-ilc" ]; then
  export STARSHIP_SESSION_KEY=$(/bin/cat {shlex.quote(str(shell_input))})
  export COLORTERM="color-$STARSHIP_SESSION_KEY" UNRELATED_CLI_OPTION="$STARSHIP_SESSION_KEY"
  /bin/echo "$STARSHIP_SESSION_KEY" > {shlex.quote(str(shell_seen))}
  exec /usr/bin/env -0
fi
exec /bin/sh "$@"
''')
    shell.chmod(0o700)
    env["SHELL"] = str(shell)
    profile = root / "profile"
    service = Runtime(profile)
    def start():
        with (root / "runtime.log").open("ab") as log:
            process = subprocess.Popen([binary, "serve", "--data-dir", profile],
                                       cwd=root, env=env, stdout=log, stderr=log)
        def stop():
            if process.poll() is None:
                process.terminate()
            process.wait(timeout=30)
        stack.callback(stop)
        def ready():
            if process.poll() is not None:
                raise RuntimeError("isolated runtime exited: " + (root / "runtime.log").read_text()[-1000:])
            path = profile / "runtime/connection.json"
            return path.is_file() and json.loads(path.read_bytes()).get("pid") == process.pid
        wait_for(ready, bool, 30)
        return stop
    stop = start()
    service.configure()
    markers, owners = [], set()
    for harness, change in (("codex", "initial"), ("pi", "harness"), ("pi", "shell"), ("pi", "provider"),
                            ("opencode", "harness"), ("opencode", "shell"), ("opencode", "provider"),
                            ("claude", "harness"), ("claude", "shell"),
                            ("codex", "harness"), ("codex", "shell"), ("codex", "model"), ("codex", "home"), ("codex", "credential")):
        same_owner = change in ("model", "shell")
        if change == "shell":
            saved_revision = service.state()["settingsRevision"]
            fresh = uuid.uuid4().hex
            shell_input.write_text(fresh)
            service.invoke("harness:detect-installations", [])
            if shell_seen.read_text().strip() != fresh:
                raise ValueError("the runtime did not acquire the changed login shell")
        if change in ("home", "credential"):
            stop()
            if change == "home":
                other = root / "second-codex-home"
                other.mkdir()
                shutil.copyfile(native / "config.toml", other / "config.toml")
                env.update(CODEX_HOME=str(other), CODEX_SQLITE_HOME=str(other))
            else:
                env["FIXTURE_KEY"] = "second-fixture-key"
                responses.expected_bearer = env["FIXTURE_KEY"]
            stop = start()
        state = service.state()
        settings = state["settings"]
        for name in captures:
            settings["pluginEnabled"]["harness:" + name] = True
        settings["moku"]["hostHarnessPreference"] = harness
        if change == "provider":
            selected = {"provider": "other-fixture", "model": "voice-replay"}
            if harness == "pi":
                selected["thinkingLevel"] = "off"
            profiles[harness] = {"useDefaultThreadSettings": False, "threadSettings": selected}
        settings["moku"]["executionHarnesses"].update(profiles)
        observations = other_route[harness] if change == "provider" else captures[harness]
        model = None
        if change == "model":
            choices = json.loads((root / "harness-presentation.json").read_text())["value"]["models"]
            current = settings["moku"]["executionHarnesses"]["codex"]["threadSettings"]
            model = next(m for m in choices if m["value"] != current["model"] and m.get("defaultReasoningEffort"))
            current.update(model=model["value"], thinking={"mode": "effort", "effort": model["defaultReasoningEffort"]})
        if change != "shell":
            saved = service.invoke("app:update-settings", [{"settings": settings, "expectedSettingsRevision": state["settingsRevision"]}])
            if saved.get("status") != "saved":
                raise ValueError(f"settings conflict for {harness}")
        marker = "role-history-" + uuid.uuid4().hex
        previous_exec = result["turns"][-1]["execution"] if result["turns"] else None
        service.invoke("moku:submit", [{"input": {"parts": [{"kind": "text", "text": marker}]}}])
        def read():
            record = next(item for item in service.state()["threads"] if item.get("moku"))
            ex = record["observation"].get("latestExecution") or {}
            if ex.get("status") in ("failed", "interrupted"):
                raise ValueError(f"{harness} execution {ex['status']}: {ex.get('error')}")
            return record if ex.get("status") == "completed" and record["harnessId"] == harness and ex["executionId"] != previous_exec else None
        try:
            record = wait_for(read, bool, 30)
        except Exception:
            owner = next(t for t in service.state()["threads"] if t.get("moku"))
            result["failedTurn"] = {"target": harness, "ownerHarness": owner["harnessId"],
                                    "observation": owner["observation"], "rows": owner.get("transcript", [])[-3:],
                                    "targetModelRequests": len(observations),
                                    "savedProfile": settings["moku"]["executionHarnesses"].get(harness)}
            raise
        if change == "shell" and service.state()["settingsRevision"] != saved_revision:
            raise ValueError("login-shell refresh changed the saved settings")
        if same_owner:
            if record["id"] != result["turns"][-1]["owner"]:
                raise ValueError(f"{change} replaced the Chief owner")
        elif record["id"] in owners:
            raise ValueError(f"{harness} reused owner {record['id']} after {change} changed")
        owners.add(record["id"])
        received = [request for request in observations if marker in channels(request)[0]]
        if len(received) != 1:
            raise ValueError(f"{harness} model received {len(received)} requests for the current marker")
        request = received[0]
        user, high = channels(request)
        expected = [*markers, marker]
        if same_owner:
            user_items = [item for item in request.get("input", request.get("messages", [])) if item.get("role") == "user"]
            latest = json.dumps(user_items[-1], ensure_ascii=False)
            if (model and request["model"] != model["value"]) or marker not in latest or any(m in latest for m in markers):
                raise ValueError(f"{change} replayed history into the current input or selected the wrong model")
            expected = [marker]
        for item in expected:
            if user.count(item) != 1 or item in high:
                raise ValueError(f"{harness} marker misplaced or duplicated on the model wire")
        witnesses = [{"marker": m, "userOccurrences": user.count(m), "instructionOccurrences": high.count(m)}
                     for m in expected]
        receipt = {}
        if markers:
            receipt = wait_for(lambda: delivery_receipt(profile, record["id"]),
                               lambda row: row.get("status") == "delivered", 8)
            if same_owner and receipt.get("attempt") != result["turns"][-1]["handoffAttempt"]:
                raise ValueError(f"{change} initiated another history delivery")
        markers.append(marker)
        entry = {"harness": harness, "transition": change, "model": request.get("model"),
                 "owner": record["id"], "execution": record["observation"]["latestExecution"]["executionId"],
                 "nativeDelivery": receipt.get("status") if not same_owner else None,
                 "handoffAttempt": receipt.get("attempt"), "priorMessages": 0 if same_owner else len(markers) - 1,
                 "modelRequestCountWithCurrentMarker": len(received),
                 "wireWitnesses": witnesses, "userInputSHA256": hashlib.sha256(user.encode()).hexdigest()}
        result["turns"].append(entry)
        print(json.dumps(entry), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    binary = args.runtime.resolve()
    result = {"revision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
              "dirty": bool(subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT)),
              "binarySHA256": hashlib.sha256(binary.read_bytes()).hexdigest(), "turns": [], "passed": False}
    metadata = subprocess.check_output([ROOT / "scripts/go.sh", "version", "-m", binary], text=True)
    info = dict(re.findall(r"^\s*build\s+(vcs\.\w+)=(.+)$", metadata, re.MULTILINE))
    if info.get("vcs.revision") != result["revision"] or info.get("vcs.modified") not in ("true", "false"):
        parser.error("build chief-runtime from the current checkout first")
    result["binarySourceDirty"] = info["vcs.modified"] == "true"
    if args.output.exists():
        parser.error("--output must be a new evidence directory")
    args.output.mkdir(parents=True)
    try:
        with lease(), tempfile.TemporaryDirectory(prefix="chief-role-handoff-") as temp:
            root = Path(temp).resolve()
            try:
                with ExitStack() as stack:
                    replay(binary, root, result, stack)
                result["passed"] = True
            finally:
                if (root / "runtime.log").is_file():
                    shutil.copyfile(root / "runtime.log", args.output / "runtime.log")
    except Exception as error:
        result["error"] = str(error)
        raise
    finally:
        (args.output / "result.json").write_text(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
