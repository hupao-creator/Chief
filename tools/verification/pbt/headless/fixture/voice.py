"""Drive production GlobalVoiceSession against the actual runtime voice lease."""
import subprocess
from copy import deepcopy

from service import equal, read_line
from settings import Settings, follow


def exercise(binary, service, control, plan, threads):
    proc = subprocess.Popen([binary, service.profile], cwd=service.root, env=service.env,
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)

    def action(command, **expected):
        proc.stdin.write((command + "\n").encode())
        state = read_line(proc, "waiting for workspace command " + command)
        for key, value in expected.items():
            equal(state[key], value, f"{command}: {key} in {state}")
        return state

    def connect(generation):
        action("wait-offer", state="connecting", generation=generation)
        action("release")
        action("wait-answer", state="connecting")
        action("release")
        action("wait-listening", generation=generation, muted=False, speaking=False, input=0, output=0)

    try:
        equal(read_line(proc, "workspace ready")["state"], "idle", "initial voice state")
        model = Settings(service)
        selected, other = threads[::(-1 if plan["thread"] else 1)]
        generation = 1
        action("toggle", state="idle", muted=False)
        action("start", state="connecting", generation=generation)
        action("wait-offer")
        def change(index):
            edit = plan["edits"][index]
            model.step(edit["field"], edit["value"])

        change(0)
        action("start", generation=generation)
        action("mute", muted=False)
        if plan["cancelAt"] in ("offer", "answer"):
            if plan["cancelAt"] == "answer":
                action("release")
                action("wait-answer", state="connecting")
            action("stop", state="stopping")
            action("wait-closing")
            action("start", state="stopping", generation=generation)
            action("release-close")
            generation += 1
        connect(generation)
        offer = f"offer-{generation}"
        control.wait("relay", offer=offer)
        with service.voice("competing") as reply:
            equal(reply.get("ok"), False, "second client voice lease")
            if "busy" not in reply["error"]["message"]:
                raise AssertionError(f"unexpected second client rejection {reply}")
        # The admitted voice input and an ordinary execution coexist. Hangup must
        # release only the media lease, even when a device operation is held.
        marker = "PBT-INPUT-SPEECH"
        control.release("speech-" + offer, marker=marker)
        speech = control.wait("input", marker=marker)
        chief = next(t for t in service.state()["threads"] if t.get("moku"))
        chief_execution = service.execution(chief["id"], "running")
        pinned = model.saved["moku"]["executionHarnesses"]["claude"]["threadSettings"]
        equal((speech["model"], speech["effort"]), (pinned["model"], pinned["effort"]),
              "spoken admission uses the selected Chief profile")
        ordinary = follow(service, selected, "PBT-INPUT-ORDINARY")
        first = control.wait("input", marker="PBT-INPUT-ORDINARY", cwd=str(service.root / selected / "project"))
        expected_profile = ("cedar", "medium") if selected == threads[0] else ("maple", "high")
        equal((first["model"], first["effort"]), expected_profile, "addressed ordinary profile during voice")

        action("levels", input=.75, output=.5, speaking=True)
        action("toggle")
        action("wait-microphone", muted=False, requests=[True])
        equal(service.thread(other)["observation"]["latestExecution"], None, "unaddressed scope")
        if plan["alternateScope"]:
            second = follow(service, other, "PBT-INPUT-OTHER")
            control.wait("input", marker="PBT-INPUT-OTHER", cwd=str(service.root / other / "project"))
            if second["executionId"] in (ordinary["executionId"], chief_execution):
                raise AssertionError("distinct admitted inputs shared an execution ID")
        requested = True
        for click in plan["clicks"]:
            action(click, state="listening", muted=False, requests=[True], generation=generation)
            if click != "start":
                requested = not requested if click == "toggle" else click == "mute"
        change(1)
        action("release")
        action("wait-muted", input=0, speaking=True, output=.5)
        action("levels", input=0, output=.5, speaking=True)
        requests = [True]
        if not requested:
            requests.append(False)
            action("wait-microphone", requests=requests)
            action("release")
            action("wait-unmuted", muted=False)
        # Stop with an actual transition suspended, even for a one-click trace.
        action("toggle")
        action("wait-microphone", muted=requested, requests=[*requests, not requested])
        action("stop", state="stopping", muted=False, input=0, output=0, speaking=False)
        action("wait-closing")
        restart = False
        for click in ["start", "start", *plan["drain"]]:
            action(click, state="stopping", generation=generation, muted=False)
            if click in ("start", "stop"):
                restart = click == "start"
        change(2)
        action("release-close")
        if not restart:
            action("wait-idle", generation=generation)
            action("start")
        generation += 1
        connect(generation)
        control.wait("relay-stop", offer=offer)
        control.wait("relay", offer=f"offer-{generation}")
        action("late-levels", speaking=False, input=0, output=0, muted=False)
        equal(service.execution(chief["id"], "running"), chief_execution, "hangup retained Chief execution")
        equal(service.execution(selected, "running"), ordinary["executionId"], "hangup retained ordinary execution")
        if plan["alternateScope"]:
            equal(service.execution(other, "running"), second["executionId"], "alternate scope during new call")
        else:
            equal(service.thread(other)["observation"]["latestExecution"], None, "foreign thread received input")
        # A different concrete profile and custom guidance must first reach the
        # native peer on the successor input. Both current executions stay live.
        next_model = "maple" if speech["model"] == "cedar" else "cedar"
        guidance = f"PBT-GUIDE-{plan['variant']}"
        draft = deepcopy(model.saved)
        draft["moku"]["executionHarnesses"]["claude"]["threadSettings"].update(model=next_model, effort="low")
        draft["moku"].update(routingPreset="custom", routingGuidance=guidance)
        model.commit(draft)
        action("stop", state="stopping")
        action("wait-closing")
        action("start")
        action("stop")
        action("release-close")
        action("wait-idle", generation=generation, muted=False)
        proc.stdin.write(b"quit\n")
        equal(proc.wait(timeout=10), 0, "voice driver exit")
        # Ordinary completions enqueue independent inputs to Chief. Hold those
        # sources until the next user admission has taken its settings snapshot.
        control.release(marker)
        equal(service.execution(chief["id"], "completed"), chief_execution, "settled original voice input")
        service.invoke("moku:submit", {"input": {"parts": [{"kind": "text", "text": "PBT-INPUT-NEXT"}]}})
        successor = control.wait("input", marker="PBT-INPUT-NEXT")
        equal((successor["model"], successor["effort"], successor["guides"]), (next_model, "low", [guidance]),
              "next admitted Chief input at the native peer")
        next_execution = service.execution(chief["id"], "running")
        if next_execution == chief_execution:
            raise AssertionError("successor reused the settled voice execution")
        control.release("PBT-INPUT-NEXT")
        equal(service.execution(chief["id"], "completed"), next_execution, "typed successor")
        control.release("PBT-INPUT-ORDINARY")
        equal(service.execution(selected, "completed"), ordinary["executionId"], "ordinary scope settled")
        if plan["alternateScope"]:
            control.release("PBT-INPUT-OTHER")
            equal(service.execution(other, "completed"), second["executionId"], "alternate scope settled")
        model.reopen()
        history = service.content(chief["id"], {"kind": "execution", "key": next_execution})
        equal([(turn["executionId"], turn["status"]) for turn in history["turns"]],
              [(next_execution, "completed")], "addressed successor after restart")
        print(f"voice generations={generation} overlappingClicks={len(plan['clicks'])} settingsPhases=3 reopens=1")
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        proc.stdin.close()
        proc.stdout.close()
