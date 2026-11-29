"""Build the native optical-button-balance study from this checkout's components."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys

source = Path(__file__).resolve().parent
repo = source.parents[1]
sys.path.insert(0, str(repo / "tools/verification"))
from native_replay import NativeReplay

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--skip-build", action="store_true", help="Reuse current native modules")
parser.add_argument("--capture", action="store_true", help="Capture the comparison window")
parser.add_argument("--open", action="store_true", help="Open the interactive comparison")
options = parser.parse_args()

if not options.skip_build:
    subprocess.run(["xcrun", "swift", "build", "--package-path", str(repo / "app/macos"),
                    "--product", "Chief"], check=True)

output = repo / ".build/optical-button-balance"
output.mkdir(exist_ok=True, parents=True)
replay = NativeReplay(repo, "OpticalBalanceDemo", "com.chief.demo.optical-button-balance")
try:
    replay.compile([source / "Comparison.swift", source / "main.swift"])
    replay.acquire()
    status = replay.run(["--capture"] if options.capture else [], timeout=60)
    stderr = (replay.root / "stderr.log").read_text() if (replay.root / "stderr.log").is_file() else ""
    if status:
        raise RuntimeError(stderr)
    if stderr.strip():
        print(stderr, flush=True)
    if options.capture:
        evidence = replay.workspace / "evidence" / "optical-balance.png"
        if not evidence.is_file():
            raise RuntimeError("Replay did not write evidence/optical-balance.png")
        shutil.copy2(evidence, output / "optical-balance.png")
    retained = output / replay.application.name
    if retained.exists():
        shutil.rmtree(retained)
    shutil.copytree(replay.application, retained, symlinks=True)
finally:
    replay.close()
print(output / "optical-balance.png", flush=True)
if options.open:
    subprocess.run(["open", "-n", str(retained)], check=True)
