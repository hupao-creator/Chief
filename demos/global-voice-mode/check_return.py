"""Compare the compact orb's displayed pixels with AppKit's hit-test lane at 2×."""
import argparse
import hashlib
import json
from pathlib import Path

import cv2
import numpy as np


def marked_frame(image):
    height, width = image.shape[:2]
    if (width, height) != (2040, 1240):
        raise ValueError("Expected the replay's 1020 × 620 pt window at 2×")
    band = image[-280:, width // 2:width // 2 + 480]
    b, g, r = cv2.split(band.astype(np.int16))
    x, y, w, h = cv2.boundingRect(((b > 190) & (r > 190) & (g < 100)).astype("uint8"))
    if not w:
        return None
    # 4:2:0 encoding can lose the outer row of a four-point color mark.
    if not (6 <= w <= 9 and 6 <= h <= 9):
        raise ValueError("Ambiguous reference mark")
    # The mark starts 8 pt beyond the detached disk. Use it as the window
    # origin for both readouts, even when the captured surface is translated.
    outer = x - 56
    lane = g[y:y+h]
    green = (lane > 160) & (lane - r[y:y+h] > 100) & (lane - b[y:y+h] > 90)
    gx, _, gw, _ = cv2.boundingRect(green.astype("uint8"))
    midline = y + h + 54  # 7 pt to the top of the orb, then one radius
    pixels = band[midline-15:midline+15, outer-160:outer+48].astype(np.int16)
    return pixels, (gx + gw / 2 - outer) / 2 if gw else None, gw / 2


def check(path):
    video = cv2.VideoCapture(str(path))
    marked = []
    try:
        for i in range(int(video.get(cv2.CAP_PROP_FRAME_COUNT))):
            ok, frame = video.read()
            if not ok:
                raise ValueError(f"Unable to decode frame {i}")
            observation = marked_frame(frame)
            if observation is not None:
                marked.append((i, *observation))
    finally:
        video.release()
    if len(marked) < 3 or marked[-1][0] - marked[0][0] + 1 != len(marked):
        raise ValueError("Missing or interrupted return measurement")

    settled = marked[-1][1]
    rows, errors = [], []
    for i, pixels, hit, width in marked:
        # Compare against the settled Bar. This sees the disk on both the pale
        # background and the dark cap, even after its blue pigment has faded.
        delta = np.max(np.abs(pixels - settled), axis=2)
        xs = np.where(delta > 8)[1]
        center = float((np.median(xs) + 0.5 - 160) / 2) if len(xs) > 400 else None
        cap_delta = round(float(delta[9:21, 42:54].mean()), 1)
        rows.append(dict(frame=i, diskCenterPt=center, hitCenterPt=hit, hitWidthPt=width, capDelta=cap_delta))
        # The probe scans every 2 pt. Allow one 60 Hz refresh of travel between
        # the native hit scan and the compositor presenting its marker.
        if center is not None and (hit is None or abs(hit - center) > 6):
            errors.append(i)
        elif hit is not None and (abs(width - 40) > 2 or hit <= -52 and cap_delta > 32):
            errors.append(i)

    centers = [r["diskCenterPt"] for r in rows if r["diskCenterPt"] is not None]
    hits = [r["hitCenterPt"] for r in rows if r["hitCenterPt"] is not None]
    intermediate = len({round(x) for x in centers if -52 < x < -4})
    follows = (centers and hits and abs(centers[0]) <= 2 and abs(hits[0]) <= 2 and min(centers) <= -50
               and min(hits) <= -54 and rows[-1]["hitCenterPt"] is None and intermediate >= 6
               and all(-9 <= b - a <= 2 for a, b in zip(centers, centers[1:])))
    return dict(passed=bool(follows and not errors), recordingSHA256=hashlib.sha256(path.read_bytes()).hexdigest(),
                intermediatePositions=intermediate, badFrames=errors, frames=rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("movie", type=Path)
    cv2.setNumThreads(1)
    result = check(parser.parse_args().movie)
    print(json.dumps(result, indent=2))
    raise SystemExit(0 if result["passed"] else 1)
