import argparse
from contextlib import ExitStack
from pathlib import Path
import shutil
import subprocess
import sys
import time

repo=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(repo))
from tools.verification.native_replay import NativeReplay
from tools.benchmarks.gate.runner import lease
from tools.benchmarks.gate.ux import native_lease

parser=argparse.ArgumentParser(description="Stage a standalone, offline, native before/after preview.")
parser.add_argument("directory",type=Path)
args=parser.parse_args()
output=args.directory.resolve()
output.mkdir(parents=True,exist_ok=True)
target=output/"OverviewMotionDemo.app"
if target.exists(): raise SystemExit("Choose a fresh destination")
with ExitStack() as owners:
    while True:
        try:
            owners.enter_context(lease())
            owners.enter_context(native_lease())
            break
        except (RuntimeError,BlockingIOError,FileExistsError) as error:
            owners.close()
            if isinstance(error,RuntimeError) and "owns this host" not in str(error): raise
            time.sleep(5)
    subprocess.run(["xcrun","swift","build","--package-path",str(repo/"app/macos"),"-c","release",
                    "-j","6","--product","Chief","-Xswiftc","-enable-testing","-Xswiftc","-DOVERVIEW_MOTION_DEMO"],
                   cwd=repo,check=True)
    replay=NativeReplay(repo,"OverviewMotionDemo","dev.chief.preview.overview-comparison",configuration="release")
    try:
        replay.compile([Path(__file__).with_name(name) for name in ("Live.swift", "WindowInputReplay.swift")],
                       extra_args=["-O","-DOVERVIEW_MOTION_DEMO"])
        shutil.copytree(replay.application,target,symlinks=True)
        with (output/"live-check.txt").open("w") as stream:
            done=subprocess.run([target/"Contents/MacOS/OverviewMotionDemo","--self-check"],
                                stdout=stream,stderr=subprocess.STDOUT,timeout=90)
        print((output/"live-check.txt").read_text()[-1800:])
        done.check_returncode()
    finally:
        replay.close()
