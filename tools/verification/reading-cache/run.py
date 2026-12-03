"""Replay the native reading cache in a fresh profile on the local filesystem."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / 'tools/benchmarks'))
from gate.runner import lease


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build_probe(folder, core):
    collector = [folder / name for name in ('Counter.c', 'Replay.swift', 'run.py')]
    for file in collector:
        shutil.copyfile(HERE / file.name, file)
    sources = sorted(core.glob('*.swift'))
    obj = folder / 'Counter.o'
    exe = folder / 'cache-replay'
    subprocess.run(['xcrun', 'clang', '-Wall', '-Werror', '-mmacosx-version-min=26.0', '-c', folder / 'Counter.c', '-o', obj], check=True)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-package-name', 'Chief',
                    '-parse-as-library', '-O', '-whole-module-optimization', '-target',
                    platform.machine() + '-apple-macosx26.0', *sources, folder / 'Replay.swift', obj,
                    '-o', exe], check=True)
    return exe, sources, collector


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--revision', required=True, help='local Git ref or WORKTREE')
    parser.add_argument('--profile-root', type=Path, help='existing directory on the volume to exercise')
    parser.add_argument('--output', type=Path, required=True, help='new measurement JSON')
    args = parser.parse_args()
    if args.output.exists():
        parser.error('output already exists')
    ref = 'HEAD' if args.revision == 'WORKTREE' else args.revision
    commit = subprocess.check_output(['git', 'rev-parse', '--verify', ref + '^{commit}'], cwd=ROOT, text=True).strip()
    with lease(), tempfile.TemporaryDirectory(prefix='chief-offline-cache-') as tmp:
        folder = Path(tmp)
        rel = Path('app/macos/Sources/Core')
        core = folder / rel
        if args.revision == 'WORKTREE':
            shutil.copytree(ROOT / rel, core)
        else:
            subprocess.run(['git', 'archive', commit, str(rel), '-o', str(folder / 'core.tar')], cwd=ROOT, check=True)
            subprocess.run(['tar', '-xf', 'core.tar'], cwd=folder, check=True)
        exe, sources, collector = build_probe(folder, core)
        with tempfile.TemporaryDirectory(prefix='chief-reading-profile-', dir=args.profile_root) as profile:
            device = subprocess.check_output(['df', '-P', profile], text=True).splitlines()[-1].split()[0]
            info = plistlib.loads(subprocess.check_output(['diskutil', 'info', '-plist', device]))
            filesystem = info.get('FilesystemType', 'unknown')
            result = subprocess.check_output([exe, profile], text=True)
        report = {'commit': commit, 'source': args.revision, 'os': platform.mac_ver()[0],
                  'arch': platform.machine(), 'filesystem': filesystem, 'swift': subprocess.check_output(['xcrun', 'swiftc', '--version'], text=True).strip(),
                  'executableSHA256': digest(exe), 'coreSHA256': {p.name: digest(p) for p in sources},
                  'collectorSHA256': {p.name: digest(p) for p in collector},
                  'samples': [json.loads(line) for line in result.splitlines()]}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open('x') as file:
        json.dump(report, file, indent=2)
        file.write('\n')


if __name__ == '__main__':
    main()
