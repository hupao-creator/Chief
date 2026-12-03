"""Check every composited frame as a notice gives up the Chief Bar."""
import argparse
import hashlib
import json
from pathlib import Path

import cv2
import numpy as np


def read(path):
    movie = cv2.VideoCapture(str(path))
    frames = []
    dots = []
    try:
        while True:
            ok, image = movie.read()
            if not ok:
                break
            if path.stem == "dispatch-expire":
                # The three colored dots appear below the bottom rim of the
                # shrinking Bar. Measure that exterior strip at capture scale.
                strip = image[672:706, 650:785].astype("int16")
                colored = (strip.max(2) - strip.min(2) > 18).astype("uint8")
                marks = cv2.connectedComponentsWithStats(colored)[2][1:]
                dots.append(sum(1 for _, _, w, h, a in marks if 4 <= w <= 15 and 4 <= h <= 15 and a >= 14))
            gray = cv2.cvtColor(cv2.resize(image, (720, 360), interpolation=cv2.INTER_AREA), cv2.COLOR_BGR2GRAY)
            contours, _ = cv2.findContours((gray < 80).astype("uint8"), cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
            boxes = [cv2.boundingRect(c) for c in contours if cv2.contourArea(c) > 300]
            shells = [(x, y, w, h) for x, y, w, h in boxes if x < 360 < x + w and y + h >= 334]
            if len(shells) != 1:
                raise ValueError(f"{path.stem} frame {len(frames)} has {len(shells)} centered shells")
            frames.append((gray, shells[0]))
        if len(frames) < 12 or len(frames) != int(movie.get(cv2.CAP_PROP_FRAME_COUNT)):
            raise ValueError(f"Incomplete recording of {path.stem}")
    finally:
        movie.release()
    return frames, dots


def contrast(frames, region, reference):
    # Compare the lettering at its settled screen position as the shell changes size.
    patches = [image[region].astype("float32") for image, _ in frames]
    ink = [p - cv2.GaussianBlur(p, (0, 0), 2) for p in patches]
    sample = ink[reference]
    if sample.std() < 10:
        raise ValueError("Unreadable reference lettering")
    return [float(np.sum(p * sample) / np.sum(sample ** 2)) for p in ink]


def travels(values):
    direction = np.sign(values[-1] - values[0])
    steps = direction * np.diff(values)
    return len(set(values)) >= 6 and steps.min() >= -2 and steps.max() < abs(values[-1] - values[0]) / 2


def eye_center(image, box):
    x, y, w, h = box
    # The resident eyes are the leading pair of bright filled shapes. The
    # permission expression raises and enlarges one eye relative to its peer.
    ink = (image[y:y + h, x:x + min(w, 112)] > 170).astype("uint8")
    boxes = cv2.connectedComponentsWithStats(ink)[2][1:]
    dots = [(a + width / 2, b + height / 2) for a, b, width, height, area in boxes
            if a > 0 and b > 0 and 3 <= width <= 19 and 2 <= height <= 24 and area >= .45 * width * height]
    pairs = [(x + (a + c) / 2, y + (b + d) / 2) for a, b in dots for c, d in dots
             if 13 <= c - a <= 26 and abs(b - d) <= 9]
    return min(pairs, default=None)


def check(directory, name, target):
    path = directory / (name + ".mp4")
    frames, dots = read(path)
    boxes = [box for _, box in frames]
    x, y, w, h = boxes[0]
    short = name == "short-talk-compose"
    talk = name.startswith("talk") or short
    source_fits = (abs(w - 560) <= 2 and (abs(h - 58) <= 2 if short else h > 75)) if talk else (
        abs(w - 400) <= 2 and abs(h - 58) <= 2)
    target_fits = max(abs(a - b) for a, b in zip(boxes[-1][2:], target)) <= 2
    centered = all(abs(x + w / 2 - 360) <= 2 for x, _, w, _ in boxes)
    eyes = [eye_center(image, box) for image, box in frames]
    located = [point for point in eyes if point is not None]
    eye_step = float(np.max(abs(np.diff(located, axis=0)))) if len(located) >= 2 else None
    eyes_travel = len(located) >= .85 * len(frames) and eye_step is not None and eye_step < 45
    axis = 3 if abs(w - target[0]) <= 2 else 2
    sizes = [b[axis] for b in boxes]
    if name == "talk-permission":
        # The permission panel briefly covers the top of the old Talk shell.
        # The lower band belongs to the Bar throughout this particular visit.
        sizes = []
        for image, _ in frames:
            columns = np.flatnonzero(np.any(image[311:316] < 80, axis=0))
            sizes.append(int(columns[-1] - columns[0] + 1))
        continuous = travels(sizes) and any(
            image[140, 360] < 80 and size > target[0] + 4 for (image, _), size in zip(frames, sizes))
    elif short:
        continuous = all(abs(bw - w) <= 2 and abs(bh - h) <= 2 for _, _, bw, bh in boxes)
    elif name.endswith("-redirect"):
        turn = sizes.index(min(sizes))
        continuous = min(sizes) > 170 and travels(sizes[:turn + 1]) and travels(sizes[turn:])
    else:
        continuous = travels(sizes)

    bottom = y + h
    # The dispatch sample is the right end of its label and model, clear of
    # the incoming editor placeholder even when both rows have the same height.
    region = np.s_[bottom - 39:bottom - 19, x + 132:x + 230]
    if talk:
        line = y + h // 2 if short else bottom - 17
        region = np.s_[line - 9:line + 10, 303:417]
    notice = contrast(frames, region, 0)
    faded = any(.08 < a < .92 for a in notice) and abs(notice[-1]) < .08
    editor = []
    if target == (560, 58):
        ex, ey, _, _ = boxes[-1]
        editor = contrast(frames, np.s_[ey + 18:ey + 40, ex + 92:ex + 186], -1)
        faded = faded and any(.08 < a < .92 for a in editor) and not any(
            a > .15 and b > .15 for a, b in zip(notice, editor))
    running_visible = not dots or any(count == 3 and width > 170 for count, width in zip(dots, sizes))
    return dict(passed=bool(source_fits and target_fits and centered and continuous and faded and eyes_travel and running_visible),
                recordingSHA256=hashlib.sha256(path.read_bytes()).hexdigest(),
                frames=len(frames), centered=centered, continuous=bool(continuous), inkHandoff=faded,
                distinctSizes=len(set(sizes)), largestStepPt=int(max(abs(np.diff(sizes)))),
                shellBounds=boxes, noticeContrast=notice, editorContrast=editor, eyeCenters=eyes,
                maxEyeStepPt=eye_step, dotsBelowShell=dots)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    directory = parser.parse_args().directory
    cv2.setNumThreads(1)
    cases = {"talk-dismiss": (168, 44), "dispatch-expire": (168, 44), "talk-compose": (560, 58),
             "dispatch-compose": (560, 58), "talk-dispatch": (400, 58), "dispatch-redirect": (560, 58),
             "short-talk-compose": (560, 58), "talk-permission": (168, 44),
             "dispatch-settings": (672, 312), "dispatch-settings-redirect": (672, 312)}
    results = {name: check(directory, name, target) for name, target in cases.items()}
    (directory / "notice-exit.json").write_text(json.dumps({
        "analysisSHA256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(), "visits": results
    }, indent=2) + "\n")
    for name, result in results.items():
        print(name, "PASS" if result["passed"] else "FAIL", result["distinctSizes"], "distinct sizes,",
              result["largestStepPt"], "pt maximum step, ink handoff", result["inkHandoff"],
              "eye step", result["maxEyeStepPt"])
    raise SystemExit(0 if all(r["passed"] for r in results.values()) else 1)
