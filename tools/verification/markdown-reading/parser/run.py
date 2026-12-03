"""Compare cold parse time and complete presentation trees using two production source snapshots."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
READING = Path("app/macos/Sources/Shared/PluginUI/Reading")
SOURCES = ["NativeMarkdownModel.swift", "NativeMarkdownParser.swift", "NativeMarkdownSourceMap.swift"]
sys.path.insert(0, str(ROOT))
from tools.benchmarks.gate.runner import lease
from tools.benchmarks.gate.ux import native_lease


def sha(data):
    return hashlib.sha256(data).hexdigest()


def output(*cmd):
    return subprocess.check_output(cmd, cwd=ROOT, text=True).strip()


def collect(args):
    build = args.build_dir.resolve()
    description = json.loads((build / "description.json").read_bytes())
    modules = {v["moduleName"]: v for v in description["swiftCommands"].values()}
    command = modules["ChiefPluginUI"]
    flags = command["otherArguments"]
    clang_flags = [part for i, flag in enumerate(flags) if flag == "-Xcc" for part in (flag, flags[i + 1])]
    linked = (build / "Chief.product/Objects.LinkFileList").read_text().splitlines()
    objects = [Path(line.strip('"')) for line in linked]
    objects = [p for p in objects if not p.parent.name.startswith("Chief")]
    for module in ("ChiefCore", "ChiefPluginAPI"):
        objects.extend(Path(p) for p in modules[module]["objects"])
    head = output("git", "rev-parse", "HEAD")
    baseline = output("git", "rev-parse", "--verify", args.baseline + "^{commit}")
    args.output.mkdir(parents=True)
    manifest = {
        "baseline": baseline, "candidateParent": head, "swift": output("xcrun", "swiftc", "--version"),
        "system": output("sw_vers"), "hardware": output("sysctl", "-n", "machdep.cpu.brand_string"),
        "collectorSHA256": {p.name: sha(p.read_bytes()) for p in (HERE / "main.swift", Path(__file__))},
        "linkedObjectsSHA256": sha(b"".join(hashlib.sha256(p.read_bytes()).digest() for p in objects)),
        "linkedObjects": len(objects), "swiftPMTarget": build.parent.name, "configuration": build.name,
        "packageResolvedSHA256": sha((ROOT / "app/macos/Package.resolved").read_bytes()), "runs": {},
    }
    rows = {}
    with tempfile.TemporaryDirectory(prefix="chief-parse-comparison-") as temporary:
        stage = Path(temporary)
        for name in ("baseline", "candidate"):
            paths = []
            for file in SOURCES:
                relative = READING / file
                data = (subprocess.check_output(["git", "show", f"{baseline}:{relative}"], cwd=ROOT)
                        if name == "baseline" else (ROOT / relative).read_bytes())
                path = stage / file
                path.write_bytes(data)
                paths.append(path)
            binary = stage / name
            subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-O", "-whole-module-optimization",
                            "-module-name", "ExecutionMarkdownProbe", "-target", flags[flags.index("-target") + 1],
                            "-I", command["importPath"], *clang_flags, *paths, HERE / "main.swift", *objects,
                            "-o", binary], cwd=ROOT, check=True, timeout=180)
            with (args.output / f"{name}.json").open("w") as file:
                subprocess.run([binary], stdout=file, check=True, timeout=90)
            rows[name] = json.loads((args.output / f"{name}.json").read_bytes())
            manifest["runs"][name] = {"sources": {p.name: sha(p.read_bytes()) for p in paths},
                                      "binarySHA256": sha(binary.read_bytes())}
    fingerprints = {name: {r["name"]: (r["sourceSHA256"], r["blocksSHA256"]) for r in samples}
                    for name, samples in rows.items()}
    before, after = fingerprints["baseline"], fingerprints["candidate"]
    mismatched = sorted(key for key in before.keys() | after.keys() if before.get(key) != after.get(key))
    manifest.update(fixtures=len(before), mismatched=mismatched)
    (args.output / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
    if mismatched:
        raise SystemExit("Presentation tree mismatch: " + ", ".join(mismatched))
    print(f"{len(before)} matching presentation trees. Evidence in {args.output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", required=True, help="Commit to compare with the worktree's current parser.")
    parser.add_argument("--build-dir", type=Path, default=ROOT / "app/macos/.build/release",
                        help="Release SwiftPM directory containing production modules and dependency objects.")
    parser.add_argument("--output", type=Path, required=True, help="New directory for samples and build identities.")
    args = parser.parse_args()
    with lease(), native_lease():
        collect(args)
