"""Check the two displayed eyes, stationary input ink, and playback during main-thread holds."""
import argparse
import json
from pathlib import Path

import cv2
import numpy as np


def eye_center(image):
    mask = (image[375:470].min(axis=2) > 170).astype("uint8")
    boxes = cv2.connectedComponentsWithStats(mask)[2][1:]
    centers = [(x + w / 2, 375 + y + h / 2) for x, y, w, h, area in boxes
               if 4 <= w <= 13 and 8 <= h <= 24 and area >= 30]
    pairs = [((ax + bx) / 2, (ay + by) / 2) for ax, ay in centers for bx, by in centers
             if 13 < bx - ax < 26 and abs(by - ay) < 7]
    return pairs[0] if len(pairs) == 1 else None


def edges(gray):
    gray = gray.astype("float32")
    return gray - cv2.GaussianBlur(gray, (0, 0), 2)


def check(directory):
    events = json.loads((directory / "events.json").read_text())
    times = {event["event"]: event["t"] for event in events}
    capture = cv2.VideoCapture(str(directory / "window.mp4"))
    frames = []
    rims = []
    rim_widths = []
    body = []
    try:
        while True:
            ok, image = capture.read()
            if not ok:
                break
            if image.shape[:2] != (960, 2300):
                raise ValueError("Expected two 575 × 480 pt native seats at 2×")
            # Sample covered ink-free material across both halves at device scale.
            # Store medians so the blinking face and a few video-codec pixels
            # cannot turn a local mark change into a whole-material pulse.
            gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)
            body.append([[np.median(gray[y:y + 10, x + offset:x + offset + 16])
                          for y in range(832, 898, 10) for x in range(452, 696, 20)]
                         for offset in (0, 1150)])
            # The same maximum intensity can be painted across ten rows when a
            # shrinking texture stretches its highlight. Measure its thickness.
            widths = []
            for offset in (0, 1150):
                profile = np.median(gray[898:924, offset + 472:offset + 680], axis=1)
                widths.append(int(np.count_nonzero(profile > np.mean(profile[:4]) + 9)))
            rim_widths.append(widths)
            image = cv2.resize(image, (1150, 480), interpolation=cv2.INTER_AREA)
            lanes = [image[:, :575], image[:, 575:]]
            rims.append([lane[452:466, 130:450].mean(axis=(1, 2)) for lane in lanes])
            # Keep only the bottom editor row and the mark's center for analysis.
            frames.append((capture.get(cv2.CAP_PROP_POS_MSEC) / 1000, [eye_center(lane) for lane in lanes],
                [cv2.cvtColor(lane[350:463, 30:310], cv2.COLOR_BGR2GRAY) for lane in lanes],
                [lane[205:275, 260:315].copy() for lane in lanes],
                [edges(cv2.cvtColor(lane[412:444, 514:530], cv2.COLOR_BGR2GRAY)) for lane in lanes]))
    finally:
        capture.release()
    results = {}
    for mode in range(2):
        for leg in range(4):
            first = times[f"m{mode}-{leg}"]
            last = times[f"done{mode}-{leg}"]
            sample = [row for row in frames if first < row[0] < last]
            tracks = [[row[1][lane] for row in sample if row[1][lane] is not None] for lane in range(2)]
            steps = [float(np.linalg.norm(np.diff(track, axis=0), axis=1).max()) for track in tracks]
            results[f"eyes-{mode}-{leg}"] = dict(frames=len(sample), resolved=list(map(len, tracks)), largestStep=steps,
                passed=len(tracks[1]) >= max(4, len(tracks[0]) - 3) and steps[1] < max(45, steps[0] * 1.5))
    # Match the settled placeholder and attachment region at its final device pixels.
    for lane in range(2):
        start = times["m1-0"]
        ref = min(frames, key=lambda row: abs(row[0] - start - .65))
        template = edges(ref[2][lane])[69:87, 49:143]
        offsets = []
        for t, _, text, _, _ in frames:
            if not start < t < times["done1-0"] - .04:
                continue
            ink = edges(text[lane])
            _, correlation, _, point = cv2.minMaxLoc(cv2.matchTemplate(ink, template, cv2.TM_CCOEFF_NORMED))
            x, y = point
            patch = ink[y:y + template.shape[0], x:x + template.shape[1]]
            if correlation > .7 and np.sum(patch * template) > .10 * np.sum(template * template):
                offsets.append([x - 49, y - 69])
        results[f"input-ink-{lane}"] = dict(offsets=offsets, passed=len(offsets) >= 5 and np.max(np.abs(offsets)) <= 1)
    # A completed shell used to replace its entire bottom highlight in one frame.
    # Check the flat section across 320 columns, including the outer shadow.
    for mode in range(2):
        start, end = times[f"m{mode}-0"], times[f"done{mode}-0"]
        settled = np.array([rim for frame, rim in zip(frames, rims) if start + .68 < frame[0] < end - .025])
        peak = np.max(np.abs(np.diff(settled, axis=0)), axis=(0, 2))
        results[f"settled-rim-{mode}"] = dict(frames=len(settled), maxRowChange=peak.tolist(),
            passed=len(settled) >= 8 and peak[1] <= max(2, peak[0] + 1))
    for leg in (1, 3):
        start, end = times[f"m0-{leg}"], times[f"done0-{leg}"]
        widths = np.array([width for frame, width in zip(frames, rim_widths) if start < frame[0] < end])
        results[f"history-fold-highlight-{leg}"] = dict(peakPixels=widths.max(axis=0).tolist(),
            passed=widths[:, 1].max() <= widths[:, 0].max() and widths[:, 1].max() > 0)
    # Once the shell has reached its seat, the material should retain its
    # original luminance. Compare excursion over the whole handoff, since a
    # sequence of one-code-value steps can be more visible than a single step.
    for mode in range(2):
        for leg in (0, 1, 3):
            start, end = times[f"m{mode}-{leg}"], times[f"done{mode}-{leg}"]
            sample = np.array([a for f, a in zip(frames, body) if start + .39 < f[0] < end - .04])
            reference = np.median(sample[-5:], axis=0)
            change = np.max(abs(np.median(sample - reference, axis=2)), axis=0)
            results[f"body-{mode}-{leg}"] = dict(frames=len(sample), excursion=change.tolist(),
                passed=len(sample) >= 8 and change[1] <= max(2, change[0] + 1))
    start, end = times["m1-0"], times["done1-0"]
    ink_frames = [frame for frame in frames if start <= frame[0] <= end - .04]
    # Track each final glyph group independently. The original spring has a
    # long tail. The fitted overview editor should be readable earlier while
    # its actual text, attachment control and send action stay at their seats.
    for name, (left, right) in {"attachment": (80, 95), "text": (110, 185), "send": (514, 530)}.items():
        onset = []
        for lane in range(2):
            samples = ([frame[4][lane] for frame in ink_frames] if name == "send" else
                       [edges(frame[2][lane])[62:94, left - 30:right - 30] for frame in ink_frames])
            template = samples[-1]
            strength = [np.sum(sample * template) / np.sum(template ** 2) for sample in samples]
            onset.append([next((f[0] - start for f, amp in zip(ink_frames, strength) if amp >= level), None)
                          for level in (.1, .5, .9)])
        results[f"input-fade-{name}"] = dict(seconds=onset, passed=all(t is not None for lane in onset for t in lane)
            and onset[1][1] < onset[0][1] and onset[1][2] - onset[1][0] <= .14)
    for mode in range(3):
        start, end = times[f"hold-{mode}"], times[f"release-{mode}"]
        held = [row for row in frames if start + .045 < row[0] < end - .035]
        if mode < 2:
            distinct = len({row[1][1] for row in held if row[1][1] is not None})
        else:
            distinct = len({int(np.sum(row[3][1].min(axis=2) > 160)) for row in held})
        results[f"held-{mode}"] = dict(frames=len(held), distinct=distinct, passed=distinct >= 3)
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    cv2.setNumThreads(1)
    result = check(args.directory)
    (args.directory / "optical.json").write_text(json.dumps(result, indent=2, default=bool))
    for name, entry in result.items():
        print(name, "pass" if entry["passed"] else "fail")
    raise SystemExit(0 if all(item["passed"] for item in result.values()) else 1)
