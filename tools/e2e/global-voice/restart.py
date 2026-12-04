# /// script
# requires-python = ">=3.11"
# dependencies = ["aiortc==1.14.0"]
# ///
"""Exercise the production workspace session against a silent loopback voice lease."""
import argparse
import asyncio
import hashlib
import json
from pathlib import Path
import platform
import secrets
import subprocess
import sys
import tempfile
from urllib.parse import unquote

from aiortc import AudioStreamTrack, RTCConfiguration, RTCPeerConnection, RTCSessionDescription

from native import FRAMEWORK, ROOT
from gate.runner import lease
from gate.ux import native_lease
from lifecycle import Blocked


async def exercise(binary, profile, result):
    token = secrets.token_hex(24)
    leases = result["leases"] = []
    errors = []
    async def handle(reader, writer):
        peer = None
        lease = None
        try:
            request = (await reader.readuntil(b"\r\n\r\n")).decode().split("\r\n")
            path = unquote(request[0].split()[1])
            headers = dict(line.lower().split(": ", 1) for line in request[1:] if ": " in line)
            if headers.get("authorization") != "bearer " + token:
                raise ValueError("unexpected loopback client")
            body = await reader.readexactly(int(headers.get("content-length", 0)))
            if path == "/events":
                data = {"type": "hello", "epoch": "replay", "clientId": "workspace",
                        "protocolVersion": int(headers["x-mokusei-protocol"])}
            elif path == "/invoke/state:load":
                data = {"ok": True, "value": {"revision": 0, "defaultCwd": str(profile), "threads": [],
                        "applicationThreads": [], "executions": [], "settings": {}, "settingsRevision": 0}}
            elif path == "/overview/context":
                data = {"ok": True}
            elif path == "/voice/global":
                lease = {"opened": asyncio.get_running_loop().time()}
                leases.append(lease)
                peer = RTCPeerConnection(RTCConfiguration(iceServers=[]))
                peer.addTrack(AudioStreamTrack())  # aiortc's built-in track emits silence.
                await peer.setRemoteDescription(RTCSessionDescription(json.loads(body)["offer"], "offer"))
                await peer.setLocalDescription(await peer.createAnswer())
                data = {"answer": peer.localDescription.sdp}
            else:
                raise ValueError("unexpected endpoint " + path)
            writer.write(b"HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: application/json\r\n\r\n"
                         + json.dumps(data).encode() + b"\n")
            await writer.drain()
            if path in ("/voice/global", "/events"):
                await reader.read()
        except (ConnectionError, asyncio.IncompleteReadError):
            pass
        except Exception as e:
            errors.append(str(e))
        finally:
            if lease is not None:
                lease["closed"] = asyncio.get_running_loop().time()
            if peer is not None:
                await peer.close()
            writer.close()

    async with await asyncio.start_server(handle, "127.0.0.1", 0) as server:
        port = server.sockets[0].getsockname()[1]
        process = await asyncio.create_subprocess_exec(binary, str(port), token, profile,
                                                      stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
        try:
            output, _ = await asyncio.wait_for(process.communicate(), 70)
        finally:
            if process.returncode is None:
                process.kill()
                await process.wait()
        if process.returncode:
            if process.returncode == 2:
                raise Blocked(output.decode().strip())
            raise RuntimeError(output.decode() or f"driver exited {process.returncode}")
    if errors or len(leases) != 2 or leases[0].get("closed", float("inf")) > leases[1]["opened"]:
        raise RuntimeError(f"Unexpected call lifetime: {leases}, {errors}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    result = {"revision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
              "dirty": bool(subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT)), "passed": False}
    try:
        with lease(), native_lease(), tempfile.TemporaryDirectory(prefix="chief-voice-restart-") as work:
            swift = ["xcrun", "swift", "build", "--package-path", str(ROOT / "app/macos"), "--target", "ChiefVoice",
                     "-Xswiftc", "-enable-testing"]
            subprocess.run(swift, check=True)
            build = Path(subprocess.check_output([*swift, "--show-bin-path"], text=True).strip())
            objects = []
            for module in ("ChiefCore", "ChiefVoice"):
                mapping = json.loads((build / f"{module}.build/output-file-map.json").read_text())
                objects.extend(row["object"] for key, row in mapping.items() if key and "object" in row)
            binary = Path(work) / "VoiceRestart"
            profile = Path(work) / "profile"
            profile.mkdir()
            subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-target",
                            f"{platform.machine()}-apple-macosx26.0", "-I", build / "Modules", "-F", FRAMEWORK,
                            "-Xlinker", "-rpath", "-Xlinker", FRAMEWORK, Path(__file__).with_suffix(".swift"),
                            *objects, "-o", binary], check=True)
            result["executableSHA256"] = hashlib.sha256(binary.read_bytes()).hexdigest()
            asyncio.run(exercise(binary, profile, result))
            result["passed"] = True
    except Blocked as error:
        result.update(status="blocked", reason=str(error))
        return 2
    except Exception as error:
        result.update(status="failed", reason=str(error))
        raise
    finally:
        args.output.write_text(json.dumps(result, indent=2) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
