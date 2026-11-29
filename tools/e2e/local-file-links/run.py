"""Check local links in mounted native readers with live Finder handoff."""
import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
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
    markdown = "\n\n" + "\n\n".join(f"[{name}](<{path}>)" for name, path in paths.items())
    original = (directory / "codex-reply.json").read_text(encoding="utf-8")
    assert "Use **café**." in original
    (directory / "codex-local-files.json").write_text(
        original.replace("Use **café**.", json.dumps(markdown, ensure_ascii=False)[1:-1]), encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--native-workbook", action="store_true", help="Also hand off the synthetic XLSX to the default app")
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    report = {"commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
              "dirty": bool(subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT)),
              "os": platform.platform(), "status": "failed"}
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
            fixtures(samples)
            replay.compile([HERE / "Replay.swift"], extra_args=["-package-name", "macos"])
            flags = ["--native-workbook"] if args.native_workbook else []
            launched = replay.run([samples, *flags], timeout=90)
            if launched or not (replay.workspace / "evidence/results.json").is_file():
                raise RuntimeError((replay.root / "stderr.log").read_text() or "Replay did not report a result")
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
