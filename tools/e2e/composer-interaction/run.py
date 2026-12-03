"""Stop waiting Chief executions from a mounted Bar backed by an isolated Runtime."""
import argparse
from importlib.util import module_from_spec, spec_from_file_location
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT))
from tools.benchmarks.gate.runner import lease
from tools.benchmarks.gate.ux import native_lease
from tools.verification.native_replay import NativeReplay

spec = spec_from_file_location("local_http", ROOT / "tools/verification/local-http/run.py")
http = module_from_spec(spec)
spec.loader.exec_module(http)


def visit(replay, runtime, output):
    work = replay.workspace
    for folder in ("home", "bin", "tmp"):
        (work / folder).mkdir(mode=0o700)
    peer = work / "bin/claude"
    peer.write_bytes(b"#!" + os.fsencode(sys.executable) + b"\n" + (HERE / "peer.py").read_bytes())
    peer.chmod(0o700)
    profile = work / "profile"
    env = {"HOME": str(work / "home"), "CFFIXED_USER_HOME": str(work / "home"), "TMPDIR": str(work / "tmp"),
           "PATH": str(work / "bin") + ":/usr/bin:/bin", "SHELL": "/usr/bin/false", "LANG": "en_US.UTF-8",
           "CHIEF_HEADLESS": "1", "ANTHROPIC_API_KEY": "fixture-only", "OPENCODE_DISABLE_MODELS_FETCH": "true",
           "OPENCODE_DISABLE_AUTOUPDATE": "true"}
    sandbox = work / "service.sb"
    sandbox.write_text('(version 1)\n(allow default)\n(deny network*)\n'
                       '(allow network-inbound (local ip "localhost:*"))\n(allow network-bind (local ip "localhost:*"))\n'
                       '(allow network-outbound (remote ip "localhost:*"))\n(deny file-write*)\n'
                       f'(allow file-write* (subpath {json.dumps(str(work))}) (literal "/dev/null"))\n')
    with (output / "service.log").open("w") as log:
        proc = subprocess.Popen(["/usr/bin/sandbox-exec", "-f", sandbox, runtime, "serve", "--data-dir", profile],
                                cwd=work, env=env, stdout=log, stderr=subprocess.STDOUT)
        try:
            descriptor = profile / "runtime/connection.json"
            http.wait_for(lambda: descriptor.is_file() or proc.poll() is not None)
            if proc.poll() is not None:
                raise RuntimeError("Isolated Runtime did not start; see service.log")
            discovery = json.loads(descriptor.read_text())
            assert discovery["pid"] == proc.pid and Path(discovery["dataDir"]).resolve() == profile.resolve()
            legacy = http.Client({**discovery, "protocolVersion": 11}, lambda **_: None)
            directories = legacy.invoke("legacy-composer", "workspace:list-known-directories")
            assert directories == [], f"Expected an empty directory list for protocol 11, got {directories!r}"
            client = http.Client(discovery, lambda **_: None)
            state = client.invoke("setup", "state:load")
            settings = state["settings"]
            settings["moku"].update(hostHarnessPreference="claude", targetHarnessIds=["claude"])
            client.invoke("setup", "app:update-settings", {"settings": settings, "expectedSettingsRevision": state["settingsRevision"]})
            status = replay.run([], timeout=85, launch_services=False, env={**os.environ, **env})
            shutil.copyfile(replay.root / "stdout.log", output / "dock.log")
            if status:
                raise RuntimeError(f"Dock replay exited {status}; see dock.log")
            reports = json.loads((work / "interruptions.json").read_text())
            assert [r["kind"] for r in reports] == ["url", "question", "permission"]
            assert all(r["status"] == "interrupted" for r in reports) and len({r["execution"] for r in reports}) == 3
            wire = work / "home/native-responses.jsonl"
            if wire.exists():
                shutil.copyfile(wire, output / wire.name)
                for line in wire.read_text().splitlines():
                    response = json.loads(line).get("response", {})
                    assert response.get("behavior") != "allow" and response.get("action") != "accept", response
            for source in (work / "interruptions.json", work / "agent-input.json", work / "editor-history.json", replay.root / "runtime-isolation.json"):
                shutil.copyfile(source, output / source.name)
        finally:
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=20)


def main():
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--runtime", required=True, type=Path)
    args.add_argument("--output", required=True, type=Path)
    args.add_argument("--configuration", choices=["debug", "release"], default="debug")
    options = args.parse_args()
    options.output.mkdir(parents=True, exist_ok=True)
    with lease(), native_lease():
        replay = NativeReplay(ROOT, "ChiefComposerInteraction", "dev.chief.replay.composer-interaction",
                              configuration=options.configuration)
        try:
            composer = ROOT / "demos/moku-panel-transition"
            replay.compile([HERE / "Replay.swift", HERE / "AgentInputReplay.swift", HERE / "EditorHistoryReplay.swift",
                            composer / "ReplaySendButton.swift", composer / "ReplayButtons.swift", composer / "ComposerDurabilityReplay.swift", composer / "ComposerTextLimitReplay.swift"])
            visit(replay, options.runtime.resolve(), options.output)
        finally:
            replay.close()


if __name__ == "__main__":
    main()
