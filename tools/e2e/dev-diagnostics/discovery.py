"""Replay Claude catalog acquisition and its development diagnostics on macOS."""
import argparse
from contextlib import closing
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import shlex
import sys
import tempfile
import time
import uuid

from run import ROOT, isolated_environment, lease, read_logs, running_runtime, sha256

PEER = ROOT / "tools/e2e/factory_reset_claude.py"
OPERATION = "discovery.probe.claude.settings"


def acquire(connection, trace):
    request = {"scope": "global", "harnessId": "claude", "refresh": True}
    headers = {"Authorization": "Bearer " + connection["token"], "Content-Type": "application/json",
               "X-Mokusei-Epoch": connection["epoch"], "X-Mokusei-Protocol": str(connection["protocolVersion"])}
    if trace:
        headers["X-Chief-Dev-Trace"] = trace
    else:
        request["executionOwner"] = "moku"
    with closing(http.client.HTTPConnection("127.0.0.1", connection["port"], timeout=60)) as client:
        client.request("POST", "/invoke/harness:settings-presentation",
                       json.dumps({"commandId": str(uuid.uuid4()), "args": [request]}), headers)
        response = client.getresponse()
        envelope = json.load(response)
        if response.status != 200 or not envelope["ok"]:
            raise ValueError("settings command failed")
        return envelope["value"]["value"]


def replay(binary, home, case, claude):
    home.mkdir()
    env = isolated_environment(home)
    config = home / ".claude"
    config.mkdir()
    settings = config / "settings.json"
    env["CLAUDE_CONFIG_DIR"] = str(config)
    auth = {"ANTHROPIC_API_KEY": "private-synthetic-key"} if case != "native-account" else {}
    if case == "cloud-account":
        auth["CLAUDE_CODE_USE_VERTEX"] = "1"
    if claude:
        env.update(ANTHROPIC_BASE_URL="http://127.0.0.1:9", DISABLE_TELEMETRY="1", DISABLE_AUTOUPDATER="1",
                   CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1")
    settings.write_text(json.dumps({"env": auth}))
    if case == "unknown-source":
        settings.unlink()
        os.mkfifo(settings)
    keychain = home / "Library/Keychains/login.keychain-db"
    keychain.parent.mkdir(parents=True)
    keychain.write_text("synthetic")
    bin_dir = home / "bin"
    bin_dir.mkdir()
    env["PATH"] = str(bin_dir) + ":" + env["PATH"]
    wrapper = bin_dir / "claude"
    target = settings if case in ("retry", "churn") else keychain
    global_file = config / ".claude.json"
    if case.startswith("global-"):
        target = global_file if case == "global-active" else home / ".claude.json"
        target.write_text("{}")
    change = "echo ' ' >> " + shlex.quote(str(target))
    if case == "retry":
        marker = home / "change-once"
        marker.touch()
        change = f'if rm {shlex.quote(str(marker))} 2>/dev/null; then {change}; fi'
    command = [str(claude)] if claude else [sys.executable, str(PEER)]
    wrapper.write_text('#!/bin/sh\n[ -f "$HOME/armed" ] || exit 1\nif [ "$1" != "--version" ]; then ' + change
                       + '; fi\nexec ' + shlex.join(command) + ' "$@"\n')
    wrapper.chmod(0o755)
    token = str(uuid.uuid4())
    digest = hashlib.sha256(token.encode()).hexdigest()[:24]
    start = int(time.time())
    available = case in ("keychain", "retry", "global-unrelated")
    warm = str(uuid.uuid4()) if claude and available else None
    with running_runtime(binary, home, environment=env) as connection:
        pid = connection["pid"]
        # Startup also requests the ordinary catalog. Join that cold read with
        # the peer unavailable so it cannot publish or consume the test mutation.
        acquire(connection, str(uuid.uuid4()))
        (home / "armed").touch()
        created_global = not global_file.exists()
        for trace in [token, *([warm] if warm else []), None]:
            value = acquire(connection, trace)
            status = value["cli"]["status"]
            models = value["models"]
            if available:
                if status != "available" or not models or (not claude and len(models) != 1):
                    raise ValueError(f"{case}: failed to publish the model")
            elif status != "unavailable" or models or "changed during discovery" not in value["cli"]["message"]:
                raise ValueError(f"{case}: published an unstable model source")
        created_global = created_global and global_file.is_file()
    deadline = time.monotonic() + 15
    while (remaining := deadline - time.monotonic()) > 0:
        events = read_logs(start, [pid], native_pids=[], timeout=remaining)[pid]
        if any(row.startswith("daemon.service completed ") for row in events):
            break
        time.sleep(.3)
    else:
        raise ValueError(f"{case}: missing shutdown log")
    traced, repeated, generated = [], [], []
    warm_digest = hashlib.sha256(warm.encode()).hexdigest()[:24] if warm else None
    begin = events.index("harness:settings-presentation received trace=" + digest)
    for row in events[begin:]:
        if not row.startswith(OPERATION + " "):
            continue
        match = re.fullmatch(re.escape(OPERATION) + r" (completed|source_changed) trace=([0-9a-f]{24})", row)
        if not match:
            raise ValueError(f"{case}: unexpected operation, phase or trace format")
        phase, identity = match.groups()
        if identity == digest:
            traced.append(phase)
        elif identity == warm_digest:
            repeated.append(phase)
        else:
            generated.append(phase)
    expected = ["source_changed", "source_changed"]
    if case == "retry":
        expected = ["source_changed", "completed"]
    elif available:
        expected = ["source_changed", "completed"] if claude and created_global else ["completed"]
    if traced != expected or repeated != (["completed"] if warm else []) or (available and generated) or (not available and set(generated) != {"source_changed"}):
        raise ValueError(f"{case}: unexpected probe phases: request={traced}, independent={generated}")
    return {"pid": pid, "models": len(models), "requestPhases": traced, "repeatPhases": repeated, "independentPhases": generated}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--claude", type=Path, help="use an installed Claude CLI for the explicit-key cases")
    args = parser.parse_args()
    claude = args.claude.resolve(strict=True) if args.claude else None
    contents = args.app.resolve() / "Contents"
    binary = contents / "MacOS/chief-runtime"
    metadata = json.loads((contents / "Resources/build-provenance.json").read_bytes())
    with lease(), tempfile.TemporaryDirectory(prefix="chief-discovery-replay-") as temp:
        names = ("keychain", "churn", "global-unrelated", "global-active")
        if not claude:
            names += ("retry", "native-account", "cloud-account", "unknown-source")
        cases = {name: replay(binary, Path(temp).resolve() / name, name, claude) for name in names}
    print(json.dumps({"status": "passed", "sourceCommit": metadata.get("sourceCommit"),
                      "sourceDirty": metadata.get("sourceDirty"), "runtimeSHA256": sha256(binary),
                      "peer": "installed" if claude else "deterministic", "peerSHA256": sha256(claude or PEER), "collectorSHA256": sha256(Path(__file__)), "cases": cases}))


if __name__ == "__main__":
    main()
