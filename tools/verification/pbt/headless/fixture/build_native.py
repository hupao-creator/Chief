"""Compile the production Core module with the property's native entry point."""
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
if sys.argv[2] == "locale":
    module, binary = "LocaleProperty", "locale-writer"
    entry = [here / "LocaleWriter.swift"]
else:
    module, binary = "VoiceProperty", "voice-driver"
    entry = [sources / "Voice/GlobalVoiceSession.swift", here / "VoiceDriver.swift"]
subprocess.run([*compiler, "-module-name", module, "-I", out, "-L", out, "-lChiefCore",
                "-Xlinker", "-rpath", "-Xlinker", out, *entry, "-o", out / binary], check=True)
