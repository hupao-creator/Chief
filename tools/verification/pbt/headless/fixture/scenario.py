"""Run the concrete, shrinkable trace supplied by Rapid."""
import json
from pathlib import Path
import sys

from service import Service, control_server
import settings


def main():
    kind, build, root, *threads = sys.argv[1:]
    build, root = Path(build).resolve(), Path(root).resolve()
    plan = json.load(sys.stdin)
    with control_server() as (control, url):
        service = Service(build / "chief-runtime", root, url)
        if kind == "settings":
            service.env["PBT_COLD_PROBE"] = "1"
        if kind == "locale":
            service.env["PBT_TAG_THREAD"] = threads[int(plan["thread"])]
        if kind == "terminal":
            service.env["PBT_NOTICE_BARRIER"] = "1"
        try:
            service.start()
            if kind == "settings":
                settings.exercise(service, control, plan, threads)
            elif kind == "thread":
                settings.idle_thread(service, control, plan, threads)
            elif kind == "capture":
                settings.captured_save(service, plan)
            elif kind == "locale":
                import output_locale
                output_locale.exercise(build, service, control, plan, threads)
            elif kind == "terminal":
                import terminal
                terminal.exercise(service, control, plan, threads)
            elif kind == "voice":
                import voice
                voice.exercise(build / "voice-driver", service, control, plan, threads)
            else:
                raise ValueError(kind)
        finally:
            control.close()
            service.stop()


if __name__ == "__main__":
    main()
