"""Measure both centered OpenCode visits recorded by --capture-voice-fold at 2×."""
import argparse
import hashlib
import json
from pathlib import Path

import cv2
import numpy as np


def measure(image):
    if image.shape[:2] != (1300, 2048):
        raise ValueError("Expected a 2× recording of the 1024 × 650 point panel")
    # ScreenCaptureKit can translate the entire window inside its first frame.
    # The fixed 8 × 12 point phase marker starts at x=64 in panel coordinates.
    blue, green, red = cv2.split(image[:400, :256].astype(np.int16))
    marker = (blue - green > 100) & (blue - red > 100)
    marker_x, _, marker_w, marker_h = cv2.boundingRect(marker.astype("uint8"))
    if abs(marker_w - 16) > 1 or abs(marker_h - 24) > 1:
        raise ValueError("Missing or ambiguous window origin marker")
    origin_x = marker_x - 128
    band = image[-260:]
    dark = cv2.cvtColor(band, cv2.COLOR_BGR2GRAY) < 88
    boxes = cv2.connectedComponentsWithStats(dark.astype("uint8"))[2][1:]
    shells = [box for box in boxes if box[0] < 1024 < box[0] + box[2] and box[2] > 200]
    if len(shells) != 1:
        raise ValueError("Missing or ambiguous centered capsule")
    x, y, w, h, _ = map(int, shells[0])
    # At 10% of a circular cap's height its edge is inset by 20% of the
    # height. Scan the top and bottom independently to catch a clipped edge.
    cap_error = 0
    for row, inset in [(0.1, 0.2), (0.2, 0.1), (0.8, 0.1), (0.9, 0.2)]:
        edges = np.flatnonzero(dark[y + round(row * (h - 1)), x:x + w])
        if not len(edges):
            raise ValueError("Missing capsule scanline")
        cap_error = max(cap_error, abs(edges[0] - inset * h), abs(w - 1 - edges[-1] - inset * h))
    blue, _, red = cv2.split(band)
    pigment = (blue > 120) & (blue.astype(np.int16) - red > 45)
    ox, oy, ow, oh = cv2.boundingRect(pigment.astype("uint8"))
    return dict(width=w / 2, height=h / 2, center=(x + w / 2 - origin_x) / 2, capError=cap_error / 2,
                orbWidth=ow / 2, orbHeight=oh / 2, gap=(ox - x - w) / 2,
                midlineOffset=(oy + oh / 2 - y - h / 2) / 2)


def check(movie, listening):
    video = cv2.VideoCapture(str(movie))
    count = int(video.get(cv2.CAP_PROP_FRAME_COUNT))
    samples = []
    try:
        for index in range(count):
            ok, image = video.read()
            if not ok:
                raise ValueError(f"Missing frame {index} in {movie}")
            samples.append(measure(image))
        if not samples or video.read()[0]:
            raise ValueError(f"Decoded frame count differs from the recording in {movie}")
    finally:
        video.release()

    widths = [s["width"] for s in samples]
    peak = widths.index(max(widths))
    middle_widths = [len({w for w in leg if 170 < w < 558})
                     for leg in (widths[:peak], widths[peak:])]
    endpoints = all(abs(samples[i]["width"] - w) <= 2 and abs(samples[i]["height"] - h) <= 2
                    for i, w, h in [(0, 168, 44), (peak, 560, 58), (-1, 168, 44)])
    bad_caps = [i for i, s in enumerate(samples) if s["capError"] > 2 or abs(s["center"] - 512) > 2
                or not (42 <= s["height"] <= 60 and 166 <= s["width"] <= 562)]
    bad_orbs = []
    for i, s in enumerate(samples):
        if listening:
            if (abs(s["orbWidth"] - 40) > 2 or abs(s["orbHeight"] - 40) > 2
                    or abs(s["gap"] - 16) > 2 or abs(s["midlineOffset"]) > 2):
                bad_orbs.append(i)
        elif s["orbWidth"]:
            bad_orbs.append(i)

    result = dict(passed=endpoints and min(middle_widths) >= 3 and not bad_caps and not bad_orbs,
                  frames=count, recordingSHA256=hashlib.sha256(movie.read_bytes()).hexdigest(),
                  endpoints=endpoints, intermediateWidths=middle_widths, maxCapErrorPt=max(s["capError"] for s in samples),
                  badCapsuleFrames=bad_caps, badOrbFrames=bad_orbs)
    if listening:
        result["missingOrbFrames"] = sum(s["orbWidth"] == 0 for s in samples)
        for key in ["orbWidth", "orbHeight", "gap", "midlineOffset"]:
            visible = [s[key] for s in samples if s["orbWidth"]]
            result[key + "RangePt"] = [min(visible), max(visible)] if visible else None
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Parent of the two voice-fold capture directories")
    directory = parser.parse_args().directory
    cv2.setNumThreads(1)
    results = {phase: check(directory / ("voice-fold-" + phase) / "window.mp4", phase == "listening")
               for phase in ["idle", "listening"]}
    print(json.dumps(results, indent=2))
    raise SystemExit(0 if all(result["passed"] for result in results.values()) else 1)
