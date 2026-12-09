"""Build the two indexed badge packs from verified local Google and Unicode inputs."""
import argparse
from concurrent.futures import ProcessPoolExecutor
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
from statistics import median
import subprocess
import tempfile

from fontTools.ttLib import TTFont
from PIL import Image, ImageChops, ImageSequence
from still_png import StillPNGCompressor

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
DEST = ROOT / "app/macos/Sources/Shared/PluginUI/NotoBadges"
FONT_SHA = "15671215ab769fdc7162a045d56fd7d7e477c51b04e6b3c761d914d8fdd6cc44"
UNICODE_SHA = "1d8a944f88d7952f7ef7c5167fef3c67995bcae24543949710231b03a201acda"
PREVIEW_SIDES = {"😂": 23, "👋": 26.5, "🎉": 24.25, "🔥": 24.75,
                 "🚀": 23, "🥳": 25.25, "😍": 23, "👍": 25.5}


def verified(path, digest):
    data = path.read_bytes()
    if sha256(data).hexdigest() != digest:
        raise ValueError(f"Source digest differs: {path}")
    return data


def supported_groups(unicode_data):
    groups = {}
    for line in unicode_data.decode().splitlines():
        if line.startswith("# subgroup: "):
            subgroup = line[len("# subgroup: "):]
        if ";" in line and not line.startswith("#"):
            points, status = line.split("#")[0].split(";")
            if status.strip() in {"fully-qualified", "component"}:
                groups["".join(chr(int(cp, 16)) for cp in points.split())] = subgroup
    go = (ROOT / "internal/core/plugin/metadata.go").read_text()
    swift = (ROOT / "app/macos/Sources/Core/NativeRGIEmoji.swift").read_text()
    if (set(groups) != set(go.split("var threadEmojiSequences = strings.Fields(`")[1].split("`")[0].split())
            or set(groups) != set(swift.split('private static let data = """')[1].split('"""')[0].split())):
        raise ValueError("Unicode input and the two production Thread catalogs differ")
    return groups


def generate_stills(font_path, glyphs, output, libdeflate):
    font = TTFont(BytesIO(verified(font_path, FONT_SHA)))
    strike = font["CBDT"].strikeData[0]
    # HarfBuzz shapes a complete sequence per line. A missing ligature must fail the build.
    shaped = subprocess.check_output(["hb-shape", "--shapers=ot", "--no-glyph-names",
        "--remove-default-ignorables", "--output-format=json", font_path],
        input="\n".join(glyphs) + "\n", text=True).splitlines()
    if len(shaped) != len(glyphs):
        raise ValueError("Incomplete HarfBuzz output")
    result, locations = {}, {}
    with output.open("wb") as pack, StillPNGCompressor(libdeflate) as compressor:
        for glyph, line in zip(glyphs, shaped):
            record, = json.loads(line)
            name = font.getGlyphName(record["g"])
            if name not in locations:
                bitmap = Image.open(BytesIO(strike[name].imageData))
                # The CBDT strike pads the original 128px square with four columns on each side.
                left = (bitmap.width - bitmap.height) // 2
                bounds = bitmap.convert("RGBA").getbbox()
                if not bounds or bounds[0] < left or bounds[2] > left + bitmap.height:
                    raise ValueError(f"Cropping would lose ink in {glyph!r}")
                square = bitmap.crop((left, 0, left + bitmap.height, bitmap.height))
                start = pack.tell()
                encoded = BytesIO()
                square.save(encoded, format="PNG", optimize=True)
                pack.write(compressor.recompress(encoded.getvalue()))
                locations[name] = {"offset": start, "length": pack.tell() - start}
            result[glyph] = locations[name]
    return result


def preserves_frames(path, frames, delays):
    with Image.open(path) as image:
        if image.n_frames != len(frames) or image.info["loop"] != 0:
            return False
        for i, original in enumerate(frames):
            image.seek(i)
            image.load()
            if (image.info["duration"] != delays[i] or
                ImageChops.difference(image.convert("RGBA").getchannel("A"),
                                      original.getchannel("A")).getbbox()):
                return False
    return True


def encode_animation(job):
    glyph, path, digest, target, cache = job
    frames, delays, extents = [], [], []
    with Image.open(BytesIO(verified(path, digest))) as source:
        for frame in ImageSequence.Iterator(source):
            rgba = frame.convert("RGBA").resize((64, 64), Image.Resampling.BOX)
            box = rgba.getchannel("A").point(lambda a: 255 if a > 64 else 0).getbbox()
            if box:
                extents.append(max(box[2] - box[0], box[3] - box[1]))
            frames.append(rgba)
            delays.append(frame.info["duration"])
    if len(frames) < 2 or min(delays) <= 0 or not extents:
        raise ValueError(f"Invalid official loop for {glyph}")
    out = cache / (path.stem + ".webp")
    frames[0].save(out, "WEBP", save_all=True, append_images=frames[1:], duration=delays,
                   loop=0, background=(0, 0, 0, 0), quality=78, method=5, minimize_size=True)
    # Some frames become equal at 64px. Keep their individual delays and exact alpha,
    # even when the animation encoder would coalesce or blend them.
    if not preserves_frames(out, frames, delays):
        with tempfile.TemporaryDirectory() as temp:
            command = ["webpmux"]
            for i, (frame, delay) in enumerate(zip(frames, delays)):
                still = Path(temp) / f"{i}.webp"
                frame.save(still, "WEBP", quality=78, method=5)
                command.extend(["-frame", str(still), f"+{delay}+0+0+0-b"])
            subprocess.run(command + ["-loop", "0", "-bgcolor", "0,0,0,0", "-o", out],
                           capture_output=True, check=True)
        if not preserves_frames(out, frames, delays):
            raise ValueError(f"Frame timing or alpha differs in {glyph}")
    # One scale per loop. Match the median ink extent of a 21pt system glyph.
    side = round(4 * max(target) * 64 / median(extents)) / 4
    return glyph, out, PREVIEW_SIDES.get(glyph, min(32, max(18, side)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", type=Path)
    parser.add_argument("--output", type=Path, default=DEST)
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--libdeflate", type=Path, required=True, help="path to the libdeflate shared library")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    groups = supported_groups(verified(args.inputs / "emoji-test.txt", UNICODE_SHA))
    stills = generate_stills(args.inputs / "NotoColorEmoji.ttf", sorted(groups), args.output / "stills.pack", args.libdeflate)
    catalog = {glyph: {"still": stills[glyph], "subgroup": groups[glyph]} for glyph in sorted(groups)}
    inputs = {}
    for line in (HERE / "animations.sha256").read_text().splitlines():
        digest, code = line.split()
        glyph = "".join(chr(int(cp, 16)) for cp in code.split("_"))
        inputs[glyph] = (args.inputs / "gif" / f"{code}.gif", digest)
    if not inputs.keys() <= groups.keys():
        raise ValueError("Animation inventory contains unsupported sequences")
    ink = json.loads(subprocess.check_output(["xcrun", "swift", HERE / "calibrate.swift"],
                     input="\n".join(inputs) + "\n", text=True))
    with tempfile.TemporaryDirectory() as temp, ProcessPoolExecutor(args.jobs) as pool:
        jobs = [(glyph, path, digest, ink[glyph], Path(temp)) for glyph, (path, digest) in sorted(inputs.items())]
        with (args.output / "animations.pack").open("wb") as pack:
            for glyph, encoded, side in pool.map(encode_animation, jobs):
                data = encoded.read_bytes()
                catalog[glyph]["animation"] = {"offset": pack.tell(), "length": len(data), "side": side}
                pack.write(data)
    rows = [json.dumps(key, ensure_ascii=False) + ":" + json.dumps(value, separators=(",", ":"))
            for key, value in catalog.items()]
    (args.output / "index.json").write_text("{\n" + ",\n".join(rows) + "\n}\n")
    print(f"{len(catalog)} indexed stills, {len(inputs)} verified official loops")


if __name__ == "__main__":
    main()
