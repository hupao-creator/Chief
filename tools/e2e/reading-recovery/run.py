"""Check reading recovery through native product components using isolated inputs."""
import argparse
from contextlib import contextmanager, ExitStack
import fcntl
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT))
from tools.benchmarks.gate.ux import native_lease
from tools.verification.native_replay import NativeReplay


@contextmanager
def replay_lease():
    path = Path(tempfile.gettempdir()) / f"mokusei-performance-{os.getuid()}.lock"
    with path.open("a") as host:
        while True:
            fcntl.flock(host, fcntl.LOCK_EX)
            with ExitStack() as leases:
                try:
                    leases.enter_context(native_lease())
                except (FileExistsError, BlockingIOError):
                    # A desktop-only replay may already own the UI. Leave the
                    # host available while it finishes.
                    fcntl.flock(host, fcntl.LOCK_UN)
                else:
                    yield
                    return
            time.sleep(2)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    output = parser.parse_args().output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    command = ["xcrun", "swift", "build", "--package-path", "app/macos", "--disable-automatic-resolution",
               "--skip-update", "-Xswiftc", "-warnings-as-errors"]
    result = {"commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
              "dirty": bool(subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT)),
              "system": platform.platform(), "build": command, "status": "failed"}
    replay = None
    try:
        with replay_lease():
            subprocess.run(command, cwd=ROOT, check=True)
            replay = NativeReplay(ROOT, "ReadingRecoveryReplay", "dev.chief.replay.reading-recovery")
            replay.compile(sorted(HERE.glob("*.swift")), extra_args=["-package-name", "macos"])
            code = replay.run([], launch_services=False)
            log = (replay.root / "stdout.log").read_text()
            if code or "Reading recovery replay passed" not in log:
                raise RuntimeError(f"Replay exited {code}\n{log[-4000:]}")
            result["status"] = "passed"
            print(log, end="")
    except Exception as error:
        result["error"] = str(error)[:8000]
        raise
    finally:
        if replay:
            replay.export(output)
            replay.close()
        (output / "report.json").write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
