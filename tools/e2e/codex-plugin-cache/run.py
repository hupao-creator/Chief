"""Replay the native curated marketplace against local Git in disposable Codex homes."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json
import shlex
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT))
from tools.benchmarks.gate.runner import lease


def run(native, root):
    wrapper = root / "codex"
    wrapper.write_text(
        "#!/bin/sh\nexport GIT_TRACE=\"$CODEX_HOME/replay.git-trace\"\nexec /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)' "
        + shlex.quote(str(native)) + ' "$@"\n'
    )
    wrapper.chmod(0o700)
    home, tmp, source = (root / name for name in ("home", "tmp", "source"))
    for directory in (home, tmp, source):
        directory.mkdir()
    env = dict(HOME=str(home), TMPDIR=str(tmp), PATH="/usr/bin:/bin:/usr/sbin:/sbin",
               CODEX_HOME=str(source), CODEX_SQLITE_HOME=str(source),
               GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=str(home / ".gitconfig"),
               GIT_ALLOW_PROTOCOL="file", GIT_TERMINAL_PROMPT="0",
               GIT_AUTHOR_DATE="2000-01-01T00:00:00Z", GIT_COMMITTER_DATE="2000-01-01T00:00:00Z")
    (source / "config.toml").write_text("""cli_auth_credentials_store = "file"
model_provider = "fixture"
[model_providers.fixture]
name = "Offline replay"
base_url = "http://127.0.0.1:1/v1"
wire_api = "responses"
requires_openai_auth = false
""")
    repo = root / "marketplace"
    repo.mkdir()

    def git(*args):
        subprocess.run(["/usr/bin/git", *args], env=env, cwd=repo, check=True,
                       stdout=subprocess.DEVNULL)

    git("init", "-q", "-b", "main")
    manifest = repo / ".agents/plugins/marketplace.json"
    manifest.parent.mkdir(parents=True)
    manifest.write_text(json.dumps({"name": "openai-curated", "plugins": []}))
    (repo / "fixture-catalog").write_text("local curated marketplace fixture\n")
    git("add", ".")
    git("-c", "user.name=fixture", "-c", "user.email=fixture@invalid",
        "commit", "-qm", "Local curated marketplace fixture")
    git("config", "--global", "url." + repo.as_uri() + ".insteadOf",
        "https://github.com/openai/plugins.git")

    replay = root / "replay"
    subprocess.run([ROOT / "scripts/go.sh", "build", "-tags", "chief_codex_cache_replay", "-o", replay,
                    "./tools/e2e/codex-plugin-cache"], cwd=ROOT, check=True)
    print(subprocess.check_output([wrapper, "--version"], env=env, cwd=root, text=True).strip(),
          flush=True)

    def launch(mode, owner):
        subprocess.run([replay, wrapper, root, mode, owner], env=env, cwd=root,
                       check=True, timeout=45)

    # With file transport as the only allowed protocol, the reload may use
    # the original URL, the rewritten path, or a configured remote name.
    def saw_marketplace_git(home):
        trace = home / "replay.git-trace"
        if not trace.exists():
            return False
        operations = ("built-in: git ls-remote ", "built-in: git fetch ",
                      "built-in: git clone ", "built-in: git upload-pack ")
        return any(any(op in line for op in operations) for line in trace.read_text().splitlines())

    launch("ordinary", "control")
    if not saw_marketplace_git(source):
        raise RuntimeError("ordinary marketplace Git activity was not captured")
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = [pool.submit(launch, "fresh", owner) for owner in ("first", "second")]
        for result in results:
            result.result()
    homes = list((root / "harness/application-tools-only").glob("thread-*"))
    if len(homes) != 2:
        raise RuntimeError("expected two distinct isolated thread homes")
    for thread in homes:
        catalog = thread / ".tmp/plugins"
        catalog.parent.mkdir(exist_ok=True)
        shutil.copytree(source / ".tmp/plugins", catalog)
        history = thread / "sessions/fixture-history"
        history.parent.mkdir(exist_ok=True)
        history.write_text("existing history")
    launch("reopen", "first")
    for thread in homes:
        if saw_marketplace_git(thread):
            raise RuntimeError("isolated app-server attempted to synchronize the marketplace")
        if (thread / "sessions/fixture-history").read_text() != "existing history":
            raise RuntimeError("retained history changed")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: python3 tools/e2e/codex-plugin-cache/run.py /absolute/native/codex")
    with lease(), tempfile.TemporaryDirectory(prefix="chief-codex-cache-") as directory:
        run(Path(sys.argv[1]).resolve(strict=True), Path(directory).resolve())
