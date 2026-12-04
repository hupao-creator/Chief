"""Observe native locale publication and a real Tag input at its batch boundary."""
import json
import subprocess
from service import equal
from settings import Settings, follow


def exercise(build, service, control, plan, threads):
    owner = threads[int(plan["thread"])]
    path = service.profile / "runtime/output-locale.json"
    model = Settings(service)
    seen = set()

    def batch(previous=None, *, run="initial"):
        def find():
            return next((e for e in control.events if e["name"] == "tag-input"
                         and e["serviceRun"] == run and owner in e["threads"] and e["token"] not in seen), None)
        while True:
            with control.condition:
                event = control.condition.wait_for(find, 12)
                if not event:
                    raise AssertionError(f"no Tag batch for {owner}; observed {control.events}")
            seen.add(event["token"])
            if event["batchId"] != previous:
                return event
            control.release("tag-" + event["token"])

    def publish(value):
        previous = path.stat().st_ino if path.exists() else None
        same = previous is not None and json.loads(path.read_text()) == {"locale": value}
        subprocess.run([build / "locale-writer", service.profile, value], cwd=service.root, env=service.env, check=True)
        equal(json.loads(path.read_text()), {"locale": value}, "private locale receipt")
        equal(path.stat().st_mode & 0o777, 0o600, "private metadata mode")
        if same:
            equal(path.stat().st_ino, previous, "repeated locale publication retained the file")
        model.observe()

    def source(n):
        marker = f"PBT-INPUT-LANG{n}"
        receipt = follow(service, owner, marker)
        control.wait("input", marker=marker, cwd=str(service.root / owner / "project"))
        control.release(marker)
        equal(service.execution(owner, "completed"), receipt["executionId"], "Tag source input completed")

    equal(path.exists(), False, "missing client locale")
    source(0)
    active = batch()
    equal((active["locale"], active["threads"]), ("zh-CN", [owner]), "missing metadata in the selected scope")
    for value in ["en-US", *plan["edits"]]:
        publish(value)
    publish(value)
    control.release("tag-" + active["token"])
    source(1)
    next_batch = batch(active["batchId"])
    equal(next_batch["locale"], value, "old Tag input held across publications; next batch reads final locale")
    control.release("tag-" + next_batch["token"])
    service.env["PBT_TAG_RUN"] = "reopen"
    model.reopen()
    equal(json.loads(path.read_text()), {"locale": value}, "published locale survived reopen")
    source(2)
    resumed = batch(run="reopen")
    equal((resumed["locale"], resumed["threads"]), (value, [owner]), "Tag reads the surviving locale on reopen")
    control.release("tag-" + resumed["token"])
    print(f"locale writes={len(plan['edits'])+2} batches=3 reopens=1")
