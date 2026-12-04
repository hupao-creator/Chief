"""Compile the production client and session from this checkout with a device peer."""
from pathlib import Path
import platform
import subprocess
import sys

here = Path(__file__).resolve().parent
sources = here.parents[4] / "app/macos/Sources"
out = Path(sys.argv[1]).resolve()
compiler = ["xcrun", "swiftc", "-parse-as-library", "-package-name", "ChiefNative",
            "-swift-version", "6", "-target", f"{platform.machine()}-apple-macosx26.0",
            "-module-cache-path", str(out / "modules")]
subprocess.run([*compiler, "-module-name", "ChiefCore", "-emit-library", "-emit-module",
                "-emit-module-path", out / "ChiefCore.swiftmodule", "-o", out / "libChiefCore.dylib",
                *sorted((sources / "Core").glob("*.swift"))], check=True)
subprocess.run([*compiler, "-module-name", "VoiceProperty", "-I", out, "-L", out, "-lChiefCore",
                "-Xlinker", "-rpath", "-Xlinker", out, sources / "Voice/GlobalVoiceSession.swift",
                here / "VoiceDriver.swift", "-o", out / "voice-driver"], check=True)
