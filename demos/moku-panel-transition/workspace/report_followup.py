"""Record a native Report follow-up in a private, nonactivating workspace."""
import argparse
import json
from pathlib import Path
import shutil
from statistics import median
import subprocess
import sys
import time
import uuid

from capture import DEMO, ROOT, Session, completed, declared_tools, find_tool, lease, native_lease, save, send, sha256, thread_state, wait_for
from collection import enable_agent

sys.path.insert(0, str(ROOT / "tools/verification"))
from native_replay import NativeReplay


def check_sidecard_hold(directory):
    events = {e["action"]: e for e in json.loads((directory / "events.json").read_text())}
    opened = events["close related executions"]
    folded = events["switch back to related executions"]
    start, end = (events[action]["seconds"] for action in ("hold main during fold", "reverse fold"))
    movie = directory / "window.mp4"
    times = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries",
        "frame=best_effort_timestamp_time", "-of", "json", movie]))["frames"]
    times = [float(f["best_effort_timestamp_time"]) for f in times]
    # The 1280 x 820 pt fixture puts the listed paper's vertical midpoint
    # between the two launcher circles. Its right edge borders the backdrop
    # even while the Report paper of the same color catches up on its left.
    y = round(opened["scanY"])
    frames = subprocess.check_output(["ffmpeg", "-v", "error", "-i", movie, "-vf",
        f"scale=1280:820,crop=1280:1:0:{y}", "-enc_time_base", "demux", "-fps_mode", "passthrough",
        "-f", "rawvideo", "-pix_fmt", "gray", "-"])
    if len(frames) != len(times) * 1280:
        raise ValueError("Sidecard frame count disagrees with the movie timestamps")
    x0 = round(opened["relatedX"] + opened["relatedWidth"])
    x1 = round(folded["relatedX"] + folded["relatedWidth"])
    reference_index = min(range(len(times)), key=lambda i: abs(times[i] - (opened["seconds"] - .12)))
    reference = frames[reference_index * 1280:(reference_index + 1) * 1280]
    gap = median(reference[x0 + 5:x0 + 10])
    paper = median(reference[x0 - 16:x0 - 8])
    if abs(paper - gap) < 3:
        raise ValueError(f"Cannot separate the Sidecard paper ({paper}) from its gap ({gap})")
    mid = (paper + gap) / 2
    sign = 1 if paper > gap else -1
    samples, reversal = [], []
    restored = events["select original source"]["seconds"]
    for i, seconds in enumerate(times):
        if not start + .006 <= seconds <= restored - .015:
            continue
        row = frames[i * 1280:(i + 1) * 1280]
        edges = [x for x in range(x0 - 4, x1 + 3)
                 if all(sign * (v - mid) > 0 for v in row[x - 6:x - 2])
                 and all(sign * (v - mid) < 0 for v in row[x + 2:x + 6])]
        sample = {"seconds": seconds, "right": min(edges, default=None)}
        if seconds <= end - .006:
            samples.append(sample)
        if seconds >= end - .030:
            reversal.append(sample)
    save(directory / "displayed-hold.json", {"scanY": y, "gapGray": gap, "paperGray": paper,
        "samples": samples, "reversal": reversal})
    positions = [sample["right"] for sample in samples]
    if (len(positions) < 3 or any(x is None for x in positions) or len(set(positions)) < 3
            or any(b < a - 1 for a, b in zip(positions, positions[1:])) or positions[-1] - positions[0] <= 2):
        raise ValueError(f"Sidecard edge did not advance during the main-thread hold: {samples}")
    # Reopening must use the edge reached in the movie. Reusing the main
    # thread's pre-hold frame jumps most of the way back in a single sample.
    edges = [sample["right"] for sample in reversal]
    if len(edges) < 4 or any(x is None for x in edges):
        raise ValueError(f"Missing visible Sidecard reversal: {reversal}")
    turnaround = edges.index(max(edges))
    travel = x1 - x0
    if (len(set(edges[turnaround:])) < 3 or edges[0] - edges[-1] < 3
            or any(abs(b - a) > travel / 2 for a, b in zip(edges, edges[1:]))
            or any(b["seconds"] - a["seconds"] > .050 for a, b in zip(reversal, reversal[1:]))):
        raise ValueError(f"Sidecard did not reverse continuously from the displayed fold: {reversal}")


def capture(runtime, output, scenarios):
    output.mkdir(parents=True, exist_ok=False)

    def log(event, **details):
        with (output / "events.jsonl").open("a") as events:
            print(json.dumps({"event": event, **details}), file=events)

    session = Session(runtime, output, uuid.uuid4().hex, log)
    replay = NativeReplay(ROOT, "ReportFollowup", "com.chief.replay.offscreen-report", accessory=True)
    references = []
    switching = "report-switch" in scenarios
    try:
        workspace = Path(__file__).parent
        replay.compile([workspace / "ReadingPanelClose.swift", workspace / "ReportFollowup.swift",
                        DEMO / "CollapseCapture.swift", DEMO / "ReplaySendButton.swift", workspace / "ReportIdentity.swift",
                        workspace / "TagReturn.swift", workspace / "SidecardFold.swift",
                        workspace / "ReportExecutionSwitch.swift", ROOT / "demos/execution-overscroll/ReplayWheel.swift"])
        save(output / "build.json", {"captureHostSHA256": sha256(replay.executable), "runtimeSHA256": sha256(runtime),
            "revision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
            "productionDiff": subprocess.check_output(["git", "diff", "HEAD", "--", "app/macos/Sources"], cwd=ROOT, text=True)})
        session.prepare()
        session.start()
        session.configure()
        peer = session.peer
        peer.count = 2 if switching else 1
        peer.title = lambda _: "Review the Overview measurements"
        peer.body = lambda _: "The previous execution completed its review."
        if "sidecard-fold" in scenarios:
            def serve_source(handler):
                if handler.path != "/source":
                    handler.send_error(404)
                    return
                page = b"<title>Review source</title><h1>Overview measurements</h1><p>The source review is complete.</p>"
                handler.send_response(200)
                handler.send_header("Content-Type", "text/html; charset=utf-8")
                handler.send_header("Content-Length", str(len(page)))
                handler.end_headers()
                handler.wfile.write(page)

            peer.server.RequestHandlerClass.do_GET = serve_source
        respond = peer.respond

        def report_response(request):
            tools = declared_tools(request)
            inputs = request.get("input", [])
            create = find_tool(tools, "create_report")
            if create:
                if any(item.get("type") == "function_call_output" for item in inputs):
                    return peer.response_events("Report complete.", None)
                args = {"title": "Overview measurements", "emoji": "📊", "shortDescription": "Read the source and follow up.",
                        "html": "<h1>Overview measurements</h1><p>The previous execution reviewed the Overview measurements. Its result is open in the right-hand column.</p>",
                        "coverHTML": "<p>Overview measurements</p>", "relatedExecutions": references}
                if "sidecard-fold" in scenarios:
                    args["html"] += f'<a id="fold-source" href="{peer.url}/source">Read source</a>'
                return peer.response_events("", {"type": "function_call", "call_id": "report_measurements", "name": create[0],
                    "namespace": create[1], "arguments": json.dumps(args)})
            metadata = request.get("text", {}).get("format", {}).get("schema")
            if not metadata and not find_tool(tools, "create_thread") and "修复完成了吗" in json.dumps(inputs, ensure_ascii=False):
                events = peer.response_events("The fix is complete. The new execution has verified the result.", None)

                def stream():
                    yield events[0]
                    time.sleep(2.4)
                    yield from events[1:4]
                    time.sleep(1.1)
                    yield from events[4:]

                return stream()
            return respond(request)

        peer.respond = report_response
        session.runtime.invoke("moku:submit", [{"input": {"parts": [{"kind": "text",
            "text": f"BENCHMARK CREATE {peer.count} completed tasks. E2E " + session.nonce}]}}])
        wait_for(lambda: peer.receipts, lambda refs: len(refs) == peer.count, 60)
        thread = peer.receipts["bench_create_01"]["threadId"]
        execution = completed(session, thread)["observation"]["latestExecution"]["executionId"]
        references.append(dict(threadId=thread, executionId=execution))
        extra = []
        if switching:
            # A follow-up can steer an in-flight title request and close its stream.
            wait_for(lambda: thread_state(session, thread), lambda row: peer.initial_result(1, row), 60)
            successor = send(session, thread, execution, "BENCH ITEM 01: E2E FOLLOWUP " + session.nonce)["executionId"]
            completed(session, thread, successor)
            neighbor = peer.receipts["bench_create_02"]["threadId"]
            neighbor_run = completed(session, neighbor)["observation"]["latestExecution"]["executionId"]
            references.append(dict(threadId=neighbor, executionId=neighbor_run))
            extra = [successor, neighbor, neighbor_run]
        if "tag-return" in scenarios or "sidecard-fold" in scenarios:
            peer.tagged_ids = {thread}
            enable_agent(session, "tag", True)
            wait_for(session.runtime.state, lambda state: any(t["id"] == thread and t.get("tags")
                     for t in state["threads"]), 90)
            enable_agent(session, "tag", False)
        enable_agent(session, "report", True)
        reports = wait_for(lambda: [item for item in session.runtime.state()["applicationThreads"]
            if item["ref"]["typeId"] == "report.document"], bool, 90)
        enable_agent(session, "report", False)
        for scenario in scenarios:
            arguments = [session.profile, reports[0]["ref"]["threadId"], thread, execution, scenario, *extra]
            log_path = session.root / "report.txt"
            command = [replay.executable, *arguments]
            if scenario == "list-return":
                log_path = session.root / "list-return.log"
                env = [flag for key, value in session.env.items() for flag in ("--env", f"{key}={value}")]
                command = ["/usr/bin/open", "-g", "-n", "-W", "--stdout", log_path, "--stderr", log_path,
                           *env, replay.application, "--args", *arguments]
            process = session.spawn(command, "report")
            status = process.wait(timeout=95)
            receipt = replay.root / "foreground.json"
            if receipt.exists():
                shutil.copy2(receipt, output / (scenario + "-foreground.json"))
                receipt.unlink()
            recording = replay.application.parent / scenario
            if recording.is_dir():
                shutil.copytree(recording, output / scenario)
            has_receipt = (recording / "observations.json").is_file() if scenario == "list-return" else recording.is_dir()
            if status or not has_receipt:
                diagnostic = log_path if log_path.is_file() else session.root / "report.txt"
                raise RuntimeError(f"{scenario} exited {status}: {diagnostic.read_text()[-3000:]}")
            if scenario == "sidecard-fold":
                check_sidecard_hold(output / scenario)
            if scenario == "report-switch":
                directory = output / scenario
                subprocess.run([sys.executable, DEMO / "check_workspace_folds.py", directory / "window.mp4",
                                directory / "positions.csv", "--report-switch"], check=True)
    finally:
        cleanup = session.close()
        save(output / "cleanup.json", cleanup)
        replay.close()
        if not cleanup["ok"] and sys.exc_info()[0] is None:
            raise RuntimeError(f"Isolated replay cleanup failed: {cleanup}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="a new directory for the movie and observations")
    parser.add_argument("--runtime", type=Path, default=ROOT / ".build/e2e/chief-runtime")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--identity", action="store_true", help="record Report entry, Close and interrupted Close")
    mode.add_argument("--list-return", action="store_true", help="record Back from a selected execution to the related list")
    mode.add_argument("--switch-executions", action="store_true", help="page between runs and check the visible Chief Bar on every frame")
    mode.add_argument("--tag-return", action="store_true", help="record Overview filters during Report Close and reopen")
    mode.add_argument("--sidecard-fold", action="store_true", help="exercise both Report sidecards and their interrupted folds")
    args = parser.parse_args()
    with lease(), native_lease():
        scenarios = ["report-send"]
        if args.switch_executions:
            scenarios = ["report-switch"]
        elif args.tag_return:
            scenarios = ["tag-return"]
        elif args.sidecard_fold:
            scenarios = ["sidecard-fold"]
        elif args.identity:
            scenarios = ["identity", "identity-reduced"]
        elif args.list_return:
            scenarios = ["list-return"]
        capture(args.runtime.resolve(), args.output.resolve(), scenarios)
