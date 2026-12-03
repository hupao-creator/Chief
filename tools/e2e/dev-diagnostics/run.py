"""Replay development command and exit-helper diagnostics in the macOS unified log."""
import argparse
from contextlib import closing, contextmanager
import hashlib
import http.client
import json
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT))
from tools.benchmarks.gate.runner import lease
from tools.e2e.report import sha256

SUBSYSTEM = "com.mokusei.native.dev.diagnostics"
CHANNEL = "state:load"


def workload(connection):
    marker = "private-" + uuid.uuid4().hex
    valid = json.dumps({"commandId": marker, "args": []}).encode()
    traces = {}
    private = [marker, connection["token"], connection["epoch"]]

    def post(case, body, status=200, error=None, *, traced=True, channel=CHANNEL, headers=None):
        fields = {"Authorization": "Bearer " + connection["token"], "Content-Type": "application/json",
                  "X-Mokusei-Epoch": connection["epoch"], "X-Mokusei-Protocol": str(connection["protocolVersion"])}
        if traced:
            token = str(uuid.uuid4())
            fields["X-Chief-Dev-Trace"] = token
            traces[case] = hashlib.sha256(token.encode()).hexdigest()[:24]
            private.append(token)
        fields.update(headers or {})
        with closing(http.client.HTTPConnection("127.0.0.1", connection["port"], timeout=10)) as client:
            client.request("POST", "/invoke/" + channel, body=body, headers=fields)
            response = client.getresponse()
            payload = json.load(response)
        if response.status != status or payload.get("ok") is not (error is None):
            raise ValueError(f"{case}: unexpected HTTP status or result envelope ({response.status})")
        if error and payload.get("error", {}).get("code") != error:
            raise ValueError(f"{case}: expected {error}")
        if not error and "threads" not in payload["value"]:
            raise ValueError(f"{case}: missing state snapshot")

    post("poll", valid, traced=False)
    post("untraced rejection", b"{}", 400, "INVALID_REQUEST", traced=False)
    post("success", valid)
    post("malformed", b"{" + marker.encode(), 400, "INVALID_REQUEST")
    post("envelope", json.dumps({"commandId": marker}).encode(), 400, "INVALID_REQUEST")
    # The runtime rejects the declared size before reading or allocating the body.
    post("oversize", b"", 400, "REQUEST_TOO_LARGE", headers={"Content-Length": str(144 * 1024 * 1024 + 1)})
    post("unauthorized", valid, 401, "UNAUTHORIZED", headers={"Authorization": "Bearer " + marker})
    post("unknown", valid, 404, "UNKNOWN_COMMAND", channel=marker)
    return traces, private


def isolated_environment(directory):
    return {"HOME": str(directory), "CFFIXED_USER_HOME": str(directory), "TMPDIR": str(directory),
            "PATH": "/usr/bin:/bin", "SHELL": "/usr/bin/false", "CHIEF_HEADLESS": "1"}


@contextmanager
def running_runtime(binary, directory):
    directory.mkdir()
    profile = directory / "profile"
    process = subprocess.Popen([binary, "serve", "--data-dir", profile], cwd=directory, env=isolated_environment(directory),
                               stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    try:
        discovery = profile / "runtime/connection.json"
        deadline = time.monotonic() + 30
        while not discovery.exists():
            if process.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError(f"runtime did not publish its connection (exit {process.poll()})")
            time.sleep(.05)
        connection = json.loads(discovery.read_bytes())
        if connection["pid"] != process.pid or Path(connection["dataDir"]).resolve() != profile:
            raise ValueError("connection did not belong to the isolated runtime")
        yield connection
    finally:
        process.terminate()
        try:
            code = process.wait(timeout=30)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
            raise
        if code != 0:
            raise RuntimeError(f"runtime exited with {code}")


def run_runtime(binary, directory):
    with running_runtime(binary, directory) as connection:
        traces, private = workload(connection)
    return connection["pid"], traces, private


def finish_runtime(executable, profile, expected_epoch="retired-epoch"):
    process = subprocess.Popen([executable, "--finish-runtime", profile, expected_epoch],
                               cwd=profile.parent, env=isolated_environment(profile.parent),
                               stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    try:
        if process.wait(timeout=10) != 0:
            raise RuntimeError("packaged exit helper did not exit normally")
    finally:
        if process.poll() is None:
            process.kill()
            process.wait(timeout=5)
    return process.pid


def read_logs(start, pids, *, native_pids=(), timeout=30):
    predicate = f'subsystem == "{SUBSYSTEM}" AND processID IN {{{", ".join(map(str, pids))}}}'
    lines = subprocess.check_output(["/usr/bin/log", "show", "--start", f"@{start}", "--style", "ndjson",
                                     "--predicate", predicate], text=True, timeout=timeout)
    messages = {pid: [] for pid in pids}
    for line in lines.splitlines():
        row = json.loads(line)
        if "eventMessage" in row:
            category = "native" if row["processID"] in native_pids else "runtime"
            if row.get("category") != category:
                raise ValueError(f"expected the {category} diagnostic category")
            messages[row["processID"]].append(row["eventMessage"])
    return messages


def verify(app, root):
    binary = app / "Contents/MacOS/chief-runtime"
    executable = app / "Contents/MacOS/Chief"
    metadata = json.loads((app / "Contents/Resources/build-provenance.json").read_bytes())
    print(json.dumps({"sourceCommit": metadata.get("sourceCommit"), "sourceDirty": metadata.get("sourceDirty"),
                      "runtimeSHA256": sha256(binary), "nativeSHA256": sha256(executable),
                      "collectorSHA256": sha256(Path(__file__)),
                      "macOS": platform.mac_ver()[0], "arch": platform.machine()}), flush=True)
    start = int(time.time())
    standalone = root / "chief-runtime"
    shutil.copy2(binary, standalone)
    quiet, _, _ = run_runtime(standalone, root / "standalone")
    with running_runtime(binary, root / "development") as connection:
        pid = connection["pid"]
        fenced = finish_runtime(executable, Path(connection["dataDir"]), "retired-" + connection["epoch"])
        # The same connection must still serve every request after the stale helper returns.
        traces, private = workload(connection)

    invalid_profile = root / "private-not-a-directory"
    invalid_profile.touch(mode=0o600)
    invalid_discovery = root / "private-invalid-discovery"
    invalid_discovery.mkdir(mode=0o700)
    metadata_dir = invalid_discovery / "runtime"
    metadata_dir.mkdir(mode=0o700)
    metadata_file = metadata_dir / "connection.json"
    metadata_file.touch(mode=0o600)
    metadata_file.write_text("{}")
    helper_failures = {finish_runtime(executable, invalid_profile): "lease_failed",
                       finish_runtime(executable, invalid_discovery): "stop_failed"}
    native_pids = [fenced, *helper_failures]
    deadline = time.monotonic() + 15
    while (remaining := deadline - time.monotonic()) > 0:
        messages = read_logs(start, [quiet, pid, *native_pids], native_pids=native_pids, timeout=remaining)
        events = messages[pid]
        # Both positive failure controls run after the quiet fenced helper.
        missing = [phase for helper_pid, phase in helper_failures.items() if not messages[helper_pid]]
        if not any(row.startswith("daemon.service completed trace=") for row in events):
            missing.append("daemon.service completed")
        if not missing:
            break
        time.sleep(.5)
    else:
        raise RuntimeError("missing unified log controls: " + ", ".join(missing))
    if messages[quiet]:
        raise ValueError("the standalone runtime emitted development diagnostics")
    if messages[fenced]:
        raise ValueError("a fenced exit helper emitted an event")
    helper_traces = set()
    for helper_pid, phase in helper_failures.items():
        rows = messages[helper_pid]
        match = re.fullmatch(rf"workspace\.exit_helper {phase} trace=([0-9a-f]{{24}})", rows[0])
        if len(rows) != 1 or not match or match[1] in helper_traces:
            raise ValueError(f"expected one {phase} event with an independent trace")
        helper_traces.add(match[1])
    requests = {}
    for row in events:
        match = re.fullmatch(r"([a-zA-Z0-9_.:-]+) ([a-zA-Z0-9_-]+) trace=([a-f0-9]{24}|)", row)
        if not match or any(value in row for value in private):
            raise ValueError("unexpected or private fields in the runtime diagnostic stream")
        operation, phase, digest = match.groups()
        if digest in (traces["unauthorized"], traces["unknown"]):
            raise ValueError("an unauthorized request or unknown route was traced")
        if operation == CHANNEL:
            requests.setdefault(digest, []).append(phase)
    expected = {"success": ["received", "invoking", "completed"],
                "envelope": ["received", "invalid_request"], "malformed": ["received", "invalid_request"],
                "oversize": ["received", "request_too_large"]}
    outcomes = {case: requests.get(traces[case], []) for case in expected}
    generated = {digest: phases for digest, phases in requests.items() if digest not in traces.values()}
    if outcomes != expected or list(generated.values()) != [["invalid_request"]] or "" in generated:
        raise ValueError(f"unexpected command phases: traced={outcomes}, untraced={list(generated.values())}")
    print(json.dumps({"status": "passed", "runtimePID": pid, "standalonePID": quiet, "standaloneEvents": 0,
                      "runtimeEvents": len(events), "commandPhases": outcomes, "untracedFailure": ["invalid_request"],
                      "fencedHelperPID": fenced, "fencedHelperEvents": 0, "exitHelperFailures": helper_failures}))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path, help="packaged Chief Native Dev.app")
    app = parser.parse_args().app.resolve()
    with lease(), tempfile.TemporaryDirectory(prefix="chief-log-replay-") as temp:
        verify(app, Path(temp).resolve())


if __name__ == "__main__":
    main()
