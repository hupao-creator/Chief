"""Measure the Settings shell and both eyes in every frame of the two native returns."""
import argparse
import csv
import hashlib
import json
from pathlib import Path

import cv2
import numpy as np


def measure(image, size):
    pixels = cv2.resize(image, size, interpolation=cv2.INTER_AREA)
    gray = cv2.cvtColor(pixels, cv2.COLOR_BGR2GRAY)
    blue, green, _ = map(int, pixels[11, 11])
    result = dict(modal="open" if green > blue + 50 else "closed" if blue > green + 50 else "unknown")
    contours, _ = cv2.findContours((gray < 128).astype("uint8"), cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    # The white fixture has only one dark surface crossing the window's centre line.
    centered = []
    for contour in contours:
        left, _, width, _ = cv2.boundingRect(contour)
        if left < size[0] / 2 < left + width and cv2.contourArea(contour) > 200:
            centered.append(contour)
    if len(centered) != 1:
        return result
    contour = centered[0]
    x, y, w, h = cv2.boundingRect(contour)
    # The resident travels from the leading header slot into the centre of the
    # compact Bar. Exclude tab lettering and the white backdrop around the corners.
    mask = np.zeros_like(gray)
    cv2.drawContours(mask, [contour], -1, 255, cv2.FILLED)
    region = np.s_[y:y + min(62, h), x:x + min(115, w)]
    ink = (gray[region] > 180) & (mask[region] > 0)
    boxes = cv2.connectedComponentsWithStats(ink.astype("uint8"))[2][1:]
    eyes = [b for b in boxes if 2 <= b[2] <= 13 and 2 <= b[3] <= 23 and b[4] >= 6]
    result.update(x=x, y=y, w=w, h=h, eyes=len(eyes))
    if len(eyes) == 2:
        result.update(eyeX=x + np.mean([bx + bw / 2 for bx, by, bw, bh, area in eyes]),
                      eyeY=y + np.mean([by + bh / 2 for bx, by, bw, bh, area in eyes]),
                      eyeHeight=int(min(b[3] for b in eyes)),
                      eyeClearance=int(min(min(by, h - by - bh) for bx, by, bw, bh, area in eyes)))
    # Sample both ends of the vertical charcoal gradient, clear of all eye ink.
    for key, fraction in [("upperInk", 0.25), ("lowerInk", 0.78)]:
        result[key] = int(gray[y + int(h * fraction), x + int(w * .72)])
    return result


def check(directory, name, size):
    reference = measure(cv2.imread(str(directory / (name + "-bar.png"))), size)
    movie = cv2.VideoCapture(str(directory / (name + "-return.mp4")))
    samples = []
    try:
        while True:
            ok, pixels = movie.read()
            if not ok:
                break
            samples.append(dict(frame=len(samples), **measure(pixels, size)))
        if len(samples) != int(movie.get(cv2.CAP_PROP_FRAME_COUNT)) or len(samples) < 12:
            raise ValueError(f"{name} did not yield a complete recording")
    finally:
        movie.release()
    with (directory / (name + "-frames.csv")).open("w", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=["frame", "modal", "x", "y", "w", "h", "eyes", "eyeX", "eyeY",
                                                    "eyeHeight", "eyeClearance", "upperInk", "lowerInk"])
        writer.writeheader()
        writer.writerows(samples)

    if reference.get("eyes") != 2 or not samples[0].get("w"):
        raise ValueError(f"{name} is missing its independent idle Bar or expanded Settings reference")
    start = samples[0]["w"]
    departure = next((i for i, r in enumerate(samples) if abs(r.get("w", 0) - start) > 2), None)
    if departure is None:
        raise ValueError(f"{name} did not start returning")
    travel = samples[max(0, departure - 1):]
    release = next((i for i, r in enumerate(travel) if r["modal"] == "closed"), None)
    missing = [r["frame"] for r in travel if "w" not in r]
    bad_eyes = [r["frame"] for r in travel if r.get("eyes") != 2 or r["eyeHeight"] < 13 or r["eyeClearance"] < 4]
    widths = [r["w"] for r in travel if "w" in r]
    tops = [r["y"] for r in travel if "y" in r]
    end = [r for r in travel if abs(r.get("w", 0) - reference["w"]) <= 1]
    def difference(rows, fields, target):
        return max((abs(r[k] - target[k]) for r in rows for k in fields if k in r and k in target), default=None)

    bounds = ["x", "y", "w", "h"]
    face = ["eyeX", "eyeY"]
    geometry_error = difference(end, bounds, reference)
    eye_error = difference(end, face, reference)
    ink_error = difference(end, ["upperInk", "lowerInk"], reference)
    handoff_step = None
    if release is not None and 0 < release < len(travel) - 1:
        if all(r["modal"] == "open" for r in travel[:release]) and all(r["modal"] == "closed" for r in travel[release:]):
            handoff_step = difference([travel[release]], bounds + face, travel[release - 1])
    continuous = (len(set(widths)) >= 8 and all(-2 <= a - b < .3 * (start - reference["w"]) for a, b in zip(widths, widths[1:]))
                  and all(b >= a - 2 for a, b in zip(tops, tops[1:])))
    landed = (len(end) >= 6 and end[-1] == travel[-1] and geometry_error <= 3 and eye_error is not None
              and eye_error <= 3 and ink_error <= 8)
    passed = not missing and not bad_eyes and continuous and landed and handoff_step is not None and handoff_step <= 1
    return dict(passed=bool(passed), recordingSHA256=hashlib.sha256((directory / (name + "-return.mp4")).read_bytes()).hexdigest(),
                capturedFrames=len(samples), returnFrames=len(travel), compactFrames=len(end),
                missingShellFrames=missing, incompleteEyeFrames=bad_eyes, continuous=continuous,
                handoffFrame=travel[release]["frame"] if release is not None else None, handoffStepPt=handoff_step,
                maxCompactBoundsErrorPt=geometry_error, maxCompactEyeErrorPt=eye_error,
                maxCompactGradientError=ink_error, restingBar=reference)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    directory = parser.parse_args().directory
    cv2.setNumThreads(1)
    result = {name: check(directory, name, size) for name, size in [("short", (820, 640)), ("tall", (1280, 1060))]}
    evidence = dict(analysisSHA256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
                    openCV=cv2.__version__, visits=result)
    (directory / "return.json").write_text(json.dumps(evidence, indent=2) + "\n")
    print(json.dumps(result))
    raise SystemExit(0 if all(r["passed"] for r in result.values()) else 1)
