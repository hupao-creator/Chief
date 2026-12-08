"""Resume an oversized saved conversation with an installed Codex app-server."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT))
from tools.benchmarks.gate.runner import lease


def saved_thread(home):
    thread = str(uuid.uuid4())
    timestamp = "2025-01-05T12:00:00Z"
    rollout = home / "sessions/2025/01/05" / f"rollout-2025-01-05T12-00-00-{thread}.jsonl"
    rollout.parent.mkdir(parents=True)
    with rollout.open("w") as stream:
        def write(kind, payload):
            print(json.dumps(dict(timestamp=timestamp, type=kind, payload=payload)), file=stream)

        write("session_meta", dict(id=thread, session_id=thread, timestamp=timestamp,
                                   cwd=str(home), originator="codex", cli_version="0.171.0",
                                   source="cli", model_provider="fixture"))
        for index in range(18):
            turn = str(uuid.uuid4())
            question = f"Fixture turn {index}"
            answer = chr(ord("a") + index) * (1024 * 1024)
            write("event_msg", dict(type="task_started", turn_id=turn))
            write("response_item", dict(type="message", role="user",
                                        content=[dict(type="input_text", text=question)]))
            write("event_msg", dict(type="user_message", message=question, kind="plain"))
            write("response_item", dict(type="message", role="assistant",
                                        content=[dict(type="output_text", text=answer)]))
            write("event_msg", dict(type="agent_message", message=answer))
            write("event_msg", dict(type="task_complete", turn_id=turn, last_agent_message=answer))
    return thread


def replay(native, home):
    (home / "config.toml").write_text('''model_provider = "fixture"
[features]
plugins = false
[model_providers.fixture]
name = "Local replay"
base_url = "http://127.0.0.1:1/v1"
wire_api = "responses"
''')
    thread = saved_thread(home)
    binary = home / "replay"
    subprocess.run([ROOT / "scripts/go.sh", "build", "-tags", "chief_codex_resume_replay",
                    "-o", binary, "./tools/e2e/codex-resume"], cwd=ROOT, check=True)
    env = dict(PATH=os.environ["PATH"], HOME=str(home), CODEX_HOME=str(home), CODEX_SQLITE_HOME=str(home))
    subprocess.run([native, "--version"], cwd=home, env=env, check=True)
    subprocess.run([binary, native, home, thread], cwd=home, env=env, timeout=45, check=True)


if __name__ == "__main__":
    if len(sys.argv) != 2 or not (native := shutil.which(sys.argv[1])):
        sys.exit("usage: python3 tools/e2e/codex-resume/run.py CODEX_EXECUTABLE")
    with lease(), tempfile.TemporaryDirectory(prefix="chief-codex-resume-") as directory:
        replay(Path(native).absolute(), Path(directory).resolve())
