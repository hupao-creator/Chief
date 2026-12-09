"""Audit the Noto bytes inside a mounted Chief.app. Optionally compare each frame to Google."""
import argparse
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path

from PIL import Image, ImageChops, ImageSequence
from generate import DEST, HERE, ROOT, verified


def validate_ranges(regions, length):
    end = 0
    for offset, size in sorted(set(regions)):
        if offset != end or size <= 0:
            raise ValueError("Invalid or overlapping pack ranges")
        end = offset + size
    if end != length:
        raise ValueError("Unreferenced or truncated pack bytes")


def audit(app, inputs):
    parent = app / "Contents/Resources/ChiefNative_ChiefPluginUI.bundle"
    root, = [p for p in (parent / "NotoBadges", parent / "Contents/Resources/NotoBadges") if p.is_dir()]
    files = {p.name: p.read_bytes() for p in root.iterdir() if p.is_file()}
    if files.keys() != {p.name for p in DEST.iterdir() if p.is_file()}:
        raise ValueError("Packaged inventory differs from source")
    for name, data in files.items():
        verified(DEST / name, sha256(data).hexdigest())
    index = json.loads(files["index.json"])
    source = (ROOT / "internal/core/plugin/metadata.go").read_text()
    rgi = source.split("var threadEmojiSequences = strings.Fields(`")[1].split("`")[0].split()
    if set(rgi) != index.keys():
        raise ValueError("Packaged catalog differs from the runtime Thread sequences")
    official = {}
    for line in (HERE / "animations.sha256").read_text().splitlines():
        digest, code = line.split()
        official["".join(chr(int(x, 16)) for x in code.split("_"))] = (code, digest)
    if {glyph for glyph, entry in index.items() if "animation" in entry} != official.keys():
        raise ValueError("Official animated sequences differ from the packaged set")

    ranges = {"stills.pack": [], "animations.pack": []}

    def image(pack, entry):
        offset, size = entry["offset"], entry["length"]
        ranges[pack].append((offset, size))
        return Image.open(BytesIO(files[pack][offset:offset + size]))

    total_frames = duration = 0
    for glyph, entry in index.items():
        with image("stills.pack", entry["still"]) as still:
            if still.format != "PNG" or still.size != (128, 128) or not still.convert("RGBA").getbbox():
                raise ValueError(f"Invalid static Noto image for {glyph}")
        if glyph not in official:
            continue
        code, digest = official[glyph]
        source = None
        if inputs:
            source = Image.open(BytesIO(verified(inputs / "gif" / (code + ".gif"), digest)))
        with image("animations.pack", entry["animation"]) as loop:
            if loop.format != "WEBP" or loop.size != (64, 64) or loop.n_frames < 2 or loop.info["loop"] != 0:
                raise ValueError(f"Invalid loop for {glyph}")
            if source and source.n_frames != loop.n_frames:
                raise ValueError(f"Frame count differs for {glyph}")
            for i, frame in enumerate(ImageSequence.Iterator(loop)):
                alpha = frame.convert("RGBA").getchannel("A")
                delay = frame.info["duration"]
                if delay <= 0:
                    raise ValueError(f"Missing delay for {glyph} frame {i}")
                if source:
                    source.seek(i)
                    original = source.convert("RGBA").resize((64, 64), Image.Resampling.BOX)
                    if delay != source.info["duration"] or ImageChops.difference(alpha, original.getchannel("A")).getbbox():
                        raise ValueError(f"Timing or transparency differs for {glyph} frame {i}")
                duration += delay
                total_frames += 1
        if source:
            source.close()
    for pack, data_ranges in ranges.items():
        validate_ranges(data_ranges, len(files[pack]))
    return {"sequences": len(index), "uniqueStillImages": len(set(ranges["stills.pack"])),
            "officialLoops": len(official), "subgroupFallbacks": len(index) - len(official),
            "animationFrames": total_frames, "durationAcrossLoopsMs": duration,
            "comparedEachSourceFrame": inputs is not None,
            "resources": {name: {"bytes": len(data), "sha256": sha256(data).hexdigest()}
                          for name, data in sorted(files.items())}}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--inputs", type=Path)
    args = parser.parse_args()
    print(json.dumps(audit(args.app, args.inputs), indent=2))
