"""Check link clicks in mounted native readers and their destination."""
import argparse
from contextlib import ExitStack
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
from threading import Thread
import zipfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path[:0] = [str(HERE.parent), str(ROOT / "tools/benchmarks"), str(ROOT / "tools/native-interaction"), str(ROOT)]
from lease import DesktopLease
from tools.benchmarks.gate.runner import lease
from tools.verification.native_replay import NativeReplay


def fixtures(directory):
    # Minimal two-sheet Office Open XML package, with no derived/user data.
    base = "http://schemas.openxmlformats.org"
    spreadsheet = base + "/spreadsheetml/2006/main"
    rel = base + "/officeDocument/2006/relationships"
    package = base + "/package/2006"
    mime = "application/vnd.openxmlformats-officedocument.spreadsheetml"
    sheets = ("First tab", "Second tab")
    parts = {
        "[Content_Types].xml": f'<Types xmlns="{package}/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        f'<Override PartName="/xl/workbook.xml" ContentType="{mime}.sheet.main+xml"/>'
        + "".join(f'<Override PartName="/xl/worksheets/sheet{i}.xml" ContentType="{mime}.worksheet+xml"/>'
                  for i in (1, 2)) + '</Types>',
        "_rels/.rels": f'<Relationships xmlns="{package}/relationships">'
        f'<Relationship Id="rId1" Type="{rel}/officeDocument" Target="xl/workbook.xml"/></Relationships>',
        "xl/workbook.xml": f'<workbook xmlns="{spreadsheet}" xmlns:r="{rel}"><sheets>'
        + "".join(f'<sheet name="{name}" sheetId="{i}" r:id="rId{i}"/>' for i, name in enumerate(sheets, 1))
        + '</sheets></workbook>',
        "xl/_rels/workbook.xml.rels": f'<Relationships xmlns="{package}/relationships">'
        + "".join(f'<Relationship Id="rId{i}" Type="{rel}/worksheet" Target="worksheets/sheet{i}.xml"/>'
                  for i in (1, 2)) + '</Relationships>',
    }
    with zipfile.ZipFile(directory / "工作簿 sample.xlsx", "w", zipfile.ZIP_DEFLATED) as workbook:
        for name, body in parts.items():
            workbook.writestr(name, body)
        for i, marker in enumerate(("Workbook preview marker", "Other worksheet marker"), 1):
            workbook.writestr(f"xl/worksheets/sheet{i}.xml",
                              f'<worksheet xmlns="{spreadsheet}"><sheetData><row r="1">'
                              f'<c r="A1" t="inlineStr"><is><t>{marker}</t></is></c></row></sheetData></worksheet>')
    (directory / "数据 sample.csv").write_text("CSV preview marker,42\n", encoding="utf-8")
    (directory / "unsupported.chief-no-handler").write_bytes(bytes(range(256)))
    (directory / "restricted.txt").touch(mode=0)
    (directory / "local sample.html").write_text("<p>HTML marker</p>", encoding="utf-8")
    (directory / "invalid.html").symlink_to("数据 sample.csv")
    (directory / "folder").mkdir()
    os.mkfifo(directory / "named pipe", 0o600)
    paths = {
        "Workbook": str(directory / "工作簿 sample.xlsx"),
        "CSV": (directory / "数据 sample.csv").as_uri(),
        "Unknown": (directory / "unsupported.chief-no-handler").as_uri(),
        "Missing": (directory / "missing.txt").as_uri(),
        "Restricted": (directory / "restricted.txt").as_uri(),
        "HTML": (directory / "local sample.html").as_uri() + "?mode=sample#section",
        "Invalid HTML": (directory / "invalid.html").as_uri(),
        "Folder": (directory / "folder").as_uri(),
        "Pipe": (directory / "named pipe").as_uri(),
    }
    return "\n\n" + "\n\n".join(f"[{name}](<{path}>)" for name, path in paths.items())


def browser_fixture(directory, stack):
    site = directory / "site"
    site.mkdir()
    (site / "preview.html").write_text(
        """<title>Execution link opened</title><button style="position:fixed;inset:0"
        onclick="document.title='Preview confirmed'">Confirm preview</button>""", encoding="utf-8")
    server = stack.enter_context(ThreadingHTTPServer(("127.0.0.1", 0),
        partial(SimpleHTTPRequestHandler, directory=str(site))))
    worker = Thread(target=server.serve_forever)
    worker.start()
    stack.callback(worker.join)
    stack.callback(server.shutdown)
    return f"[Open preview](http://127.0.0.1:{server.server_port}/preview.html?from=execution#preview)"


def write_sample(directory, markdown, with_history):
    original = (directory / "codex-reply.json").read_text(encoding="utf-8")
    assert "Use **café**." in original
    sample = json.loads(original.replace("Use **café**.", json.dumps(markdown, ensure_ascii=False)[1:-1]))
    if with_history:
        # A first execution stays in the main reader. A completed predecessor
        # gives the running execution its own sidecard.
        previous = json.loads((directory / "codex-retained.json").read_text().replace('"run"', '"previous"'))
        sample["thread"]["turns"] = previous["thread"]["turns"] + sample["thread"]["turns"]
        sample["previous"] = {"turn": previous["turn"], "execution": previous["execution"]}
    (directory / "codex-local-files.json").write_text(json.dumps(sample, ensure_ascii=False), encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--native-workbook", action="store_true", help="Also hand off the synthetic XLSX to the default app")
    mode.add_argument("--execution-browser", action="store_true", help="Click a web link as Execution switches to Browser")
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    report = {"commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
              "dirty": bool(subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT)),
              "os": platform.platform(), "command": sys.argv, "status": "failed"}
    replay = None
    try:
        with ExitStack() as locks:
            locks.enter_context(lease())
            desktop = DesktopLease(Path("/private/tmp/mokusei-ui-verification.lock"), "local-file-links")
            locks.callback(desktop.close)
            report["desktop"] = desktop.acquire()
            replay = NativeReplay(ROOT, "Chief File Link Replay", "dev.chief.replay.local-file-links")
            replay.acquire()
            samples = replay.workspace / "samples"
            samples.mkdir()
            subprocess.run(["./scripts/go.sh", "run", "-tags", "chief_transcript_replay",
                            "./tools/e2e/thread-transcript", str(samples)], cwd=ROOT, check=True,
                           env=dict(os.environ, GOPROXY="off"))
            write_sample(samples, browser_fixture(samples, locks) if args.execution_browser else fixtures(samples),
                         with_history=args.execution_browser)
            replay.compile([HERE / "Replay.swift", HERE / "ExecutionBrowser.swift"], extra_args=["-package-name", "macos"])
            flags = ["--execution-browser"] if args.execution_browser else []
            if args.native_workbook:
                flags.append("--native-workbook")
            launched = replay.run([samples, *flags], timeout=90)
            if launched or not (replay.workspace / "evidence/results.json").is_file():
                raise RuntimeError((replay.root / "stderr.log").read_text() or "Replay did not report a result")
            if not args.execution_browser:
                generated = output / "quick-look"
                generated.mkdir()
                with (output / "quick-look.log").open("w") as log:
                    subprocess.run(["/usr/bin/qlmanage", "-p", "-o", str(generated), str(samples / "工作簿 sample.xlsx")],
                                   stdout=log, stderr=subprocess.STDOUT, timeout=20, check=True)
                sheets = [file.read_bytes() for file in generated.rglob("*.html")]
                for marker in (b"Workbook preview marker", b"Other worksheet marker"):
                    if not any(marker in sheet for sheet in sheets):
                        raise RuntimeError("Quick Look did not produce both worksheet contents")
        report["status"] = "passed"
    except Exception as error:
        report["error"] = str(error)[:2000]
        raise
    finally:
        if replay:
            replay.export(output)
            replay.close()
        (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))


if __name__ == "__main__":
    main()
