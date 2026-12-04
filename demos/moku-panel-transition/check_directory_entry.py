"""Measure the centered Landing input in every frame of --directory-entry."""
import sys
from pathlib import Path

import cv2
import numpy as np


def check(folder):
    movie = cv2.VideoCapture(str(folder / "window.mp4"))
    samples = []
    try:
        while True:
            ok, pixels = movie.read()
            if not ok:
                break
            gray = cv2.cvtColor(pixels, cv2.COLOR_BGR2GRAY)
            if gray.shape != (520, 1440):
                raise ValueError("Expected the 720 × 260 pt Landing replay at 2×")
            # Sample the flat glass away from the editor, and the bright plus
            # in its own column over the full vertical travel of the row.
            shell = np.flatnonzero(gray[:, 900] < 96)
            plus = np.nonzero(gray[230:323, 160:190] > 145)[0]
            if not shell.size or not plus.size:
                raise ValueError(f"Missing glass or attachment button in frame {len(samples)}")
            samples.append((shell[0], shell[-1], 230 + (plus.min() + plus.max()) / 2))
        if len(samples) < 2 or len(samples) != int(movie.get(cv2.CAP_PROP_FRAME_COUNT)):
            raise ValueError("Incomplete directory entry recording")
    finally:
        movie.release()

    top, bottom, plus = np.array(samples).T / 2
    height = bottom - top
    center = (top + bottom) / 2
    inset = bottom - plus
    if abs(height[-1] - height[0] - 43) > 1 or len(set(height)) < 4 or min(np.diff(height)) < -1:
        raise ValueError(f"Expected a progressive 43 pt expansion: {height}")
    if max(abs(center - center[0])) > 1 or max(abs(inset - inset[0])) > 4:
        raise ValueError(f"Shell or editor left its seat: centers {center}, button insets {inset}")
    print(f"{len(samples)} frames, {len(set(height))} heights, {height[-1] - height[0]} pt expansion, "
          f"maximum button inset drift {max(abs(inset - inset[0]))} pt")


if __name__ == "__main__":
    check(Path(sys.argv[1]))
