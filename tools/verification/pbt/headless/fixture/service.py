"""One disposable CLI, its public HTTP client and native peer barriers per trace."""
from contextlib import contextmanager, ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import http.client
import json
import os
from pathlib import Path
import selectors
import subprocess
import sys
import threading
import time
import uuid


def equal(actual, expected, label):
    if actual != expected:
        raise AssertionError(f"{label}\nexpected {expected!r}\nobserved {actual!r}")


def read_line(process, label, timeout=18):
    # Pipes are unbuffered; readiness and the actual line are the barrier.
    with selectors.DefaultSelector() as selector:
        selector.register(process.stdout, selectors.EVENT_READ)
        if not selector.select(timeout):
            raise TimeoutError(label)
    line = process.stdout.readline()
    if not line:
        raise RuntimeError(f"{label}: process exited {process.poll()}")
    return json.loads(line)


class Control:
    def __init__(self):
        self.condition = threading.Condition()
        self.events = []
        self.replies = {}
        self.closed = False

    def record(self, event):
        with self.condition:
            self.events.append(event)
            self.condition.notify_all()
            gate = event.get("gate")
            if gate and not self.condition.wait_for(lambda: gate in self.replies or self.closed, 40):
                raise TimeoutError(f"unreleased fixture barrier {gate}")
            return self.replies.get(gate, {})

    def wait(self, name, **fields):
        def match():
            return next((row for row in self.events if row["name"] == name
                         and all(row.get(key) == value for key, value in fields.items())), None)
        with self.condition:
            found = self.condition.wait_for(match, 12)
            if not found:
                raise TimeoutError(f"missing {name} {fields}, observed {self.events}")
            return found

    def release(self, gate, **values):
        with self.condition:
            self.replies[gate] = values
            self.condition.notify_all()

    def close(self):
        with self.condition:
            self.closed = True
            self.condition.notify_all()


@contextmanager
def control_server():
    control = Control()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            reply = control.record(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
            self.send_response(200)
            self.end_headers()
            try:
                self.wfile.write(json.dumps(reply).encode())
            except (BrokenPipeError, ConnectionResetError):
                pass  # A retired native relay can no longer receive its speech.

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield control, f"http://127.0.0.1:{server.server_port}"
        finally:
            control.close()
            server.shutdown()
            thread.join()


class Rejected(Exception):
    pass


class Service:
    def __init__(self, binary, root, control_url):
        self.binary = binary
        self.root = root
        self.profile = root / "profile"
        self.process = None
        directory = root / "bin"
        directory.mkdir()
        for name in ("claude", "codex"):
            path = directory / name
            path.write_bytes(b"#!" + os.fsencode(sys.executable) + b"\n" + Path(__file__).with_name("peer.py").read_bytes())
            path.chmod(0o700)
        self.env = {"HOME": str(root), "TMPDIR": str(root), "PATH": f"{directory}:/usr/bin:/bin",
                    "CHIEF_HEADLESS": "1", "SHELL": "/bin/sh", "PBT_CONTROL": control_url,
                    "CODEX_HOME": str(root / "codex"), "CLAUDE_CONFIG_DIR": str(root / "claude"),
                    "CFFIXED_USER_HOME": str(root), "ANTHROPIC_API_KEY": "fixture",
                    "HTTP_PROXY": "http://127.0.0.1:1", "HTTPS_PROXY": "http://127.0.0.1:1",
                    "NO_PROXY": "localhost,127.0.0.1,::1"}
        for name in ("codex", "claude"):
            (root / name).mkdir()
        # Codex also searches /Applications and Spotlight, independently of PATH.
        # Only our stdio peers may run as agents, including during cold discovery.
        self.policy = root / "loopback.sb"
        self.policy.write_text('(version 1)\n(allow default)\n(deny network-outbound)\n'
                               '(allow network-outbound (remote ip "localhost:*") (remote unix-socket))\n'
                               '(deny process-exec (regex #"/(codex|claude|agy|pi|opencode|mdfind)$"))\n'
                               f'(allow process-exec (subpath {json.dumps(str(directory))}))\n')

    def start(self):
        self.stopping = False
        self.process = subprocess.Popen(["/usr/bin/sandbox-exec", "-f", self.policy, self.binary,
                                         "serve", "--data-dir", self.profile],
                                        cwd=self.root, env=self.env, stdout=subprocess.PIPE, bufsize=0)
        ready = read_line(self.process, "headless daemon ready")
        self.connection = json.loads((self.profile / "runtime/connection.json").read_text())
        equal((ready["status"], ready["pid"], self.connection["pid"], self.connection["epoch"],
               Path(self.connection["dataDir"]).resolve()),
              ("running", self.process.pid, self.process.pid, ready["epoch"], self.profile), "profile ownership")
        c = self.connection
        self.headers = {"Authorization": "Bearer " + c["token"], "X-Mokusei-Protocol": str(c["protocolVersion"]),
                        "X-Mokusei-Epoch": c["epoch"], "Content-Type": "application/json"}

    def begin_shutdown(self):
        if not self.stopping and self.process.poll() is None:
            self.process.terminate()
            self.stopping = True

    def stop(self):
        if self.process is None:
            return
        process = self.process
        try:
            self.begin_shutdown()
            equal(process.wait(timeout=12), 0, "headless shutdown")
        finally:
            self.process = None
            if process.poll() is None:
                process.kill()
                process.wait()
            process.stdout.close()

    def request(self, method, path, body=None, *, epoch=None):
        client = http.client.HTTPConnection("127.0.0.1", self.connection["port"], timeout=12)
        try:
            headers = self.headers if epoch is None else {**self.headers, "X-Mokusei-Epoch": epoch}
            client.request(method, path, json.dumps(body) if body is not None else None, headers)
            return client, client.getresponse()
        except BaseException:
            client.close()
            raise

    def invoke(self, command, *args, epoch=None):
        body = {"args": args, "commandId": f"{time.time_ns() // 1000000}_{uuid.uuid4()}"}
        client, response = self.request("POST", "/invoke/" + command, body, epoch=epoch)
        try:
            result = json.loads(response.read())
            if not result["ok"]:
                raise Rejected(f"{command}: {result['error']}")
            equal(response.status, 200, command)
            return result["value"]
        finally:
            client.close()

    def state(self):
        return self.invoke("state:load")

    def content(self, ident, scope):
        with ExitStack() as streams:
            client, events = self.request("GET", "/events")
            streams.callback(client.close)
            streams.callback(events.close)
            hello = json.loads(events.readline())
            subscription = str(uuid.uuid4())
            api, reply = self.request("POST", "/thread-content/subscription", {
                "clientId": hello["clientId"], "subscriptionId": subscription,
                "target": {"threadId": ident, "scope": scope}})
            streams.callback(api.close)
            equal(json.loads(reply.read())["ok"], True, "content subscription")
            while line := events.readline():
                message = json.loads(line)
                event = message.get("event", {})
                if message["type"] == "thread-content" and event.get("subscriptionId") == subscription:
                    equal(event["type"], "snapshot", "addressed content snapshot")
                    return event["value"]
            raise EOFError("event stream ended before the requested content")

    @contextmanager
    def voice(self, offer):
        with ExitStack() as streams:
            events, stream = self.request("GET", "/events")
            streams.callback(events.close)
            streams.callback(stream.close)
            hello = json.loads(stream.readline())
            equal(hello["type"], "hello", "event lease")
            call, answer = self.request("POST", "/voice/global", {"clientId": hello["clientId"], "offer": offer})
            streams.callback(call.close)
            streams.callback(answer.close)
            yield json.loads(answer.readline())

    def thread(self, ident):
        return next(row for row in self.state()["threads"] if row["id"] == ident)

    def execution(self, ident, status):
        deadline = time.monotonic() + 12
        while True:
            row = self.thread(ident)
            execution = row["observation"]["latestExecution"]
            if execution and execution["status"] == status:
                return execution["executionId"]
            if time.monotonic() >= deadline:
                raise TimeoutError(f"thread {ident}: wanted {status}, saw {execution}")
            # Poll a durable predicate. Elapsed time never satisfies the oracle.
            threading.Event().wait(.01)
