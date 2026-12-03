"""Check macOS menu shortcuts against isolated Chief processes with Vim off and on."""
import argparse
from pathlib import Path
import os
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import uuid

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / "tools/benchmarks"))
from adapter import UI, wait_for
from build import validate
from collection import activate
from gate.ux import ui_lease
from operator_input import bundle
from report import save
from vim_navigation import keyboard


def run(session, executable, driver, runtime, mode):
    profile = session.root / mode
    profile.mkdir(mode=0o700)
    socket = profile / "ui.sock"
    command = [str(executable)]
    if mode == "demo":
        command += ["--demo"]
    else:
        save(profile / "desktop-preferences.json", {"onboardingCompleted": True, "vimNavigationEnabled": mode == "on"})
        command += ["--runtime", str(runtime), "--data-dir", str(profile), "--automation-socket", str(socket)]
    env = {key: os.environ[key] for key in ("USER", "LOGNAME", "LANG", "TMPDIR") if key in os.environ}
    env.update(HOME=str(profile), PATH="/usr/bin:/bin")
    with (session.output / f"{mode}.log").open("w") as log:
        session.app = subprocess.Popen(command, env=env, stdout=log, stderr=log)
        try:
            activate(session)
            with keyboard(session, executable, driver) as key:
                wait_for(lambda: key("dump"), lambda nodes: any(n["role"] == "AXWindow" for n in nodes), 15)
                if mode != "demo":
                    ui = UI(socket, session.app.pid)
                    ready = wait_for(ui.request, lambda page: page and page["page"] == "overview"
                                     and page["mounted"] and "settings.open" in page["actions"], 40)
                    save(session.output / f"{mode}-overview.json", ready)
                    wait_for(lambda: key("window-focused"), bool, 8)
                    menu = wait_for(lambda: key("menu"), lambda items: any(item["key"] == "," and item["enabled"] == "true"
                             for item in items), 15)
                    bindings = {(item["title"], item["key"].lower(), item["modifiers"]) for item in menu}
                    for en, zh, char, modifiers in [
                        ("Quit", "退出", "q", "0"), ("Settings…", "设置…", ",", "0"),
                        ("Overview", "会话俯瞰", "k", "0"), ("Compose", "输入", "b", "1"),
                        ("Reload", "重新载入", "r", "0"), ("Actual Size", "实际大小", "0", "0"),
                        ("Zoom In", "放大", "+", "0"), ("Zoom Out", "缩小", "-", "0"),
                        ("Chief User Guide", "Chief 使用指南（英文）", "?", "0"),
                        ("Start Voice Mode", "开始语音模式", "v", "1"),
                    ]:
                        if not any((label, char, modifiers) in bindings for label in (en, zh)):
                            raise AssertionError(f"Missing menu shortcut for {en}")
                    key("shortcut", ",")
                    def settings_open():
                        return any(n["id"] == "settings-close" for n in key("dump"))
                    wait_for(settings_open, bool, 10)
                    key("key", "esc")
                    wait_for(settings_open, lambda visible: not visible, 10)
                key("shortcut", "q")
                status = session.app.wait(timeout=10)
                if status != 0:
                    raise RuntimeError(f"{mode} exited with status {status}")
                save(session.output / f"{mode}.json", {"mode": mode, "pid": session.app.pid, "exitCode": status})
        finally:
            if session.app.poll() is None:
                session.app.terminate()
                session.app.wait(timeout=10)
            if mode != "demo":
                subprocess.run([runtime, "stop", "--data-dir", profile], env=env, stdout=log, stderr=log,
                               timeout=45, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    app = (ROOT / "app/macos/.build/debug/Chief").resolve()
    runtime = (ROOT / ".build/e2e/chief-runtime").resolve()
    args.output.mkdir(parents=True)
    save(args.output / "artifacts.json", {"app": validate(app), "runtime": validate(runtime)})
    with ui_lease(), tempfile.TemporaryDirectory(prefix="chief-keys-", dir="/private/tmp") as work:
        session = SimpleNamespace(root=Path(work), output=args.output, nonce=uuid.uuid4().hex)
        executable = bundle(app, session)
        driver = session.root / "keyboard"
        subprocess.run(["xcrun", "swiftc", "-warnings-as-errors", Path(__file__).with_name("vim_keyboard.swift"),
                        "-o", driver], check=True, timeout=60)
        for mode in ("off", "on", "demo"):
            run(session, executable, driver, runtime, mode)


if __name__ == "__main__":
    main()
