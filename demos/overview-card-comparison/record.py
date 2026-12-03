"""Build both render paths into the same Release replay and film the same mounted controls."""
import argparse
from pathlib import Path
import hashlib
import json
import os
import select
import shutil
import subprocess
import sys
import tempfile
from contextlib import ExitStack,contextmanager
import time

repo = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(repo))
from tools.benchmarks.gate.runner import lease
from tools.benchmarks.gate.ux import native_lease
from tools.verification.native_replay import NativeReplay

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

ap = argparse.ArgumentParser()
ap.add_argument("output", type=Path)
ap.add_argument("--wallpaper", type=Path, required=True)
display_choice = ap.add_mutually_exclusive_group(required=True)
display_choice.add_argument("--virtual-display", type=Path)
display_choice.add_argument("--display-id", type=int)
args = ap.parse_args()
out = args.output.resolve()
out.mkdir(parents=True, exist_ok=False)
flags = ["-c","release","-j","6","--product","Chief","-Xswiftc","-enable-testing","-Xswiftc","-DOVERVIEW_MOTION_DEMO"]
@contextmanager
def available_host():
    while True:
        stack = ExitStack()
        try:
            stack.enter_context(lease())
            stack.enter_context(native_lease())
        except (BlockingIOError,FileExistsError,RuntimeError) as error:
            stack.close()
            if isinstance(error,RuntimeError) and "owns this host" not in str(error):
                raise
            time.sleep(5)
            continue
        with stack:
            yield
        return

with available_host():
    with (out/"production-build.log").open("w") as log:
        subprocess.run(["xcrun","swift","build","--package-path",str(repo/"app/macos"),*flags],
                       cwd=repo,stdout=log,stderr=subprocess.STDOUT,check=True)
    replay = NativeReplay(repo, "OverviewMotion", "dev.chief.replay.overview-motion", configuration="release")
    try:
        shutil.copyfile(args.wallpaper, replay.application/"Contents/Resources/wallpaper.jpg")
        replay.compile([Path(__file__).with_name("Recorder.swift")],extra_args=["-O","-DOVERVIEW_MOTION_DEMO"])
        app = out/"OverviewMotion.app"
        shutil.copytree(replay.application,app,symlinks=True)
    finally:
        replay.close()
    subject = repo / "app/macos/Sources/Host/Overview"
    files = [subject/"NativeOverviewCardMotion.swift",subject/"NativeOverviewCompositedFrame.swift",
             subject/"NativeOverviewCanvas.swift",repo/"app/macos/Sources/Composition/Demo/DemoWorkspace.swift",
             Path(__file__).with_name("Recorder.swift"),app/"Contents/MacOS/OverviewMotion"]
    manifest={"base":subprocess.check_output(["git","rev-parse","HEAD"],cwd=repo,text=True).strip(),
              "inputs":{str(p):sha(p) for p in files},"buildOptions":flags}
    (out/"manifest.json").write_text(json.dumps(manifest,indent=2)+"\n")
    display = None
    try:
        if args.virtual_display:
            display = subprocess.Popen([args.virtual_display],stdout=subprocess.PIPE,text=True)
            if not select.select([display.stdout],[],[],10)[0]:
                raise RuntimeError("Recording display did not start")
            display_id=display.stdout.readline().strip()
            if not display_id.isdigit():
                raise RuntimeError("Recording display did not publish an ID")
        else:
            display_id=str(args.display_id)
        for method in ["timeline","composited"]:
            take = out/method
            take.mkdir()
            with tempfile.TemporaryDirectory(prefix="chief-native-replay-") as temporary:
                root=Path(temporary)
                work=root/"workspace"
                work.mkdir()
                staged=root/"OverviewMotion.app"
                shutil.copytree(app,staged,symlinks=True)
                with (take/"log.txt").open("w") as log:
                    env={**os.environ,"CHIEF_DEMO_DISPLAY":display_id}
                    proc=subprocess.run([staged/"Contents/MacOS/OverviewMotion","--"+method],cwd=work,
                                        env=env,stdout=log,stderr=subprocess.STDOUT,timeout=110)
                if (work/"capture").exists():
                    shutil.copytree(work/"capture",take,dirs_exist_ok=True)
                print(method, "exit",proc.returncode,flush=True)
                if proc.returncode:
                    print((take/"log.txt").read_text()[-3600:])
                    raise SystemExit(proc.returncode)
    finally:
        if display is not None:
            display.terminate()
            display.wait(timeout=8)
