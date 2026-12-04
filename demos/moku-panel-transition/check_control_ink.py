"""Measure the action and status seats in a production Dock --control-ink movie."""
import argparse
import json
from pathlib import Path

import cv2
import numpy as np

from check_overview import read_frames


def check_rim_fade(name, times, lit):
    peaks = lit.max(axis=0)
    if min(peaks) < 25:
        raise ValueError(f"Wave did not light both caps on {name}: {peaks}")
    peak_times = times[lit.argmax(axis=0)]
    fading = (times[:, None] > peak_times) & (lit > .05 * peaks) & (lit < .5 * peaks)
    if not fading.any(axis=0).all():
        raise ValueError(f"Missing an intermediate fade on one or both caps on {name}")
    last_lit = [times[counts > .05 * peak][-1] for counts, peak in zip(lit.T, peaks)]
    release = np.asarray(last_lit) - peak_times
    # Use the observed cap-to-cap travel and allow one frame for sampling.
    limit = (peak_times[1] - peak_times[0]) / 3 + np.median(np.diff(times))
    if max(release) > limit:
        raise ValueError(f"Rim lingered on {name}: left/right {release.round(3)}s, limit {limit:.3f}s")
    return {"leftSeconds": float(release[0]), "rightSeconds": float(release[1]), "limitSeconds": float(limit)}


def check(folder):
    receipt = json.loads((folder / "observations.json").read_text())
    if not receipt["foregroundUnchanged"]:
        raise ValueError("Capture changed the foreground owner")
    reduced = receipt["reduceMotion"]
    events = {row["event"]: row["seconds"] for row in receipt["events"]}
    frames, bands = read_frames(folder)
    times = np.array([row["pts"] for row in frames])

    def interval(start, end):
        selected = (times >= start) & (times < end)
        if not selected.any():
            raise ValueError(f"No displayed frame in {start:.3f}–{end:.3f}s")
        return selected

    # Both coordinates are in window points, relative to the same band as the
    # Overview geometry checker. Use the movie's own settled icons as references.
    seat = bands[:, 14:57, 590:632].astype(float)
    stop = seat[0]
    send = seat[interval(events["same-role"] - .12, events["same-role"] + .12)].mean(axis=0)
    difference = send - stop
    if np.max(np.abs(difference)) < 70:
        raise ValueError("Missing distinct settled action glyphs")
    progress = ((seat - stop) * difference).sum(axis=(1, 2)) / (difference ** 2).sum()
    legs = {}
    for name, end in [("send", "same-role"), ("stop", "partial-send"), ("partial-send", "fold")]:
        values = progress[interval(events[name] - .035, events[end])]
        legs[name] = values.round(3).tolist()
        intermediate = np.any((values > .08) & (values < .92))
        if not intermediate:
            raise ValueError(f"No intermediate action ink on {name}: {legs[name]}")
        if name == "partial-send" and not (.12 < values.max() < .98 and values[-1] < .06):
            raise ValueError(f"Action ink missed the partial return: {legs[name]}")
    editing = interval(0, events["fold"] - .05)
    if any(abs(f["width"] - 560) > 2 or abs(f["center"] - 359.5) > 2
           for f, admitted in zip(frames, editing) if admitted):
        raise ValueError("Typing or changing the action moved the shell")
    steady = progress[interval(events["same-role"], events["stop"] - .035)]
    if max(abs(steady - 1)) > .08:
        raise ValueError("Typing restarted the Send reveal")

    # Remove the slowly varying glass background. The first part of the label
    # excludes the configuration, which is free to move when the sentence fits.
    statuses = {}
    handoffs = {}
    for region, left, right in [("status", 246, 337), ("configuration", 356, 415)]:
        area = bands[:, 20:50, left:right]
        ink = np.array([cv2.morphologyEx(row, cv2.MORPH_TOPHAT, np.ones((7, 7), np.uint8))
                        for row in area], dtype=float)
        for name, end in [("started", "next-dispatch"), ("failed", "accepted-first")]:
            t = events[name]
            before = ink[np.flatnonzero(times <= t - .085)[-1]]
            after = ink[np.flatnonzero(times < events[end] - .045)[-1]]
            old = (before > 90) & (after < 20)
            new = (after > 90) & (before < 20)
            if min(old.sum(), new.sum()) < 10:
                raise ValueError(f"Cannot distinguish {region} letters for {name}")
            # A variable-rate movie holds a frame until the next presentation.
            # Include the frame on screen at the left edge of the observation.
            first = np.searchsorted(times, t - .045, side="right") - 1
            last = np.searchsorted(times, events[end] - .045)
            rows = ink[first:last]
            a = rows[:, old].mean(axis=1) / before[old].mean()
            b = rows[:, new].mean(axis=1) / after[new].mean()
            key = f"{name}-{region}"
            statuses[key] = np.stack([a, b], axis=1).round(3).tolist()
            if min(a[0], b[-1]) < .8:
                raise ValueError(f"Missing fitted {region} on {name}: {statuses[key]}")
            # Count readable glyph pixels in the union of the settled letter shapes.
            # A bright wave on the glass alone cannot stand in for these glyphs.
            letters = (before > 75) | (after > 75)
            counts = (rows[:, letters] > 65).sum(axis=1)
            minimum = min((before[letters] > 65).sum(), (after[letters] > 65).sum())
            if counts.min() < .35 * minimum:
                raise ValueError(f"Lost {region} ink on {name}: {counts.min()} of {minimum}")
            if name == "started" and not reduced:
                intermediate = (a > .12) & (a < .88)
                if not intermediate.any() or not ((b > .12) & (b < .88)).any():
                    raise ValueError(f"No intermediate glyph exchange for {region}")
                handoffs[region] = float(times[first + np.flatnonzero(b > .5)[0]])
            elif np.max(np.minimum(a, b)) > .2:
                raise ValueError(f"Superimposed labels on {name}: {statuses[key]}")

    if handoffs and handoffs["configuration"] <= handoffs["status"]:
        raise ValueError(f"Configuration changed before the crest reached it: {handoffs}")
    # Sample the top and bottom of the glass, clear of text, eyes and Stop.
    margin = np.concatenate((bands[:, 12:20, 178:542], bands[:, 52:59, 178:542]), axis=1).astype(float)
    resting_frames = interval(events["started"] - .22, events["started"] - .045)
    baseline = np.median(margin[resting_frames], axis=0)
    bright = (margin - baseline > 29).sum(axis=1)
    # These outer 14-point strips contain glass clear of the eye and action seats.
    caps = np.stack((bands[:, 5:65, 160:174], bands[:, 5:65, 546:560]), axis=1)
    resting = np.median(caps[resting_frames], axis=0)
    cap_ink = (caps - resting > 12).sum(axis=(2, 3))
    waves = {}
    rim_fades = {}
    for name, end in [("started", events["next-dispatch"]), ("accepted-first", times[-1])]:
        start = events[name]
        visible = interval(start, end)
        hits = []
        for i in np.flatnonzero(visible):
            weights = bright[i]
            if weights.sum() >= 12:
                hits.append((times[i], float(np.average(np.arange(len(weights)), weights=weights))))
        centers = [x for _, x in hits]
        if reduced:
            if centers:
                raise ValueError(f"Traveling ink appeared with Reduce Motion on {name}")
        elif (len(centers) < 8 or min(centers[:3]) > 75 or max(centers[-3:]) < 285
              or np.min(np.diff(centers)) < -25 or np.quantile(np.diff(centers), .1) < -5
              or hits[-1][0] - start > 1.72):
            raise ValueError(f"Expected one left-to-right receipt wave on {name}: {hits}")
        else:
            rim_fades[name] = check_rim_fade(name, times[visible], cap_ink[visible])
        waves[name] = centers
    quiet = interval(events["next-dispatch"] + .035, events["accepted-first"] - .035)
    if np.any(bright[quiet].sum(axis=1) >= 12):
        raise ValueError("Waiting or a failed receipt produced a traveling wave")
    return dict(frames=len(frames), reduceMotion=reduced, actionLegs=legs, statusLegs=statuses,
                waveCenters=waves, glyphHandoffs=handoffs, rimFades=rim_fades,
                sameRoleMaxDeviation=float(max(abs(steady - 1))),
                samples=[dict(row, action=round(float(v), 3)) for row, v in zip(frames, progress)])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    result = check(args.folder)
    args.output.write_text(json.dumps(result, indent=2) + "\n")
    print(f"Checked {result['frames']} frames")
