"""Finds scene changes and makes a small picture of each scene. Reads the video once, in small size."""
import json
import os
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

from . import media as video
from ..core.imaging import JobError

WIDTH = 160
THRESHOLD = 22.0  # mean change of hue, saturation and brightness, 0..255
RATIO = 3.0  # a cut changes much more than the frames around it


def find_cuts(change, min_len):
    """Positions of cuts. change[n] is the difference between frame n and n - 1."""
    cuts, last = [], 0
    for n in range(1, len(change)):
        near = np.r_[change[max(1, n - 5):n], change[n + 1:n + 6]]
        if change[n] < THRESHOLD or change[n] < RATIO * (np.median(near) if len(near) else 0) + 4:
            continue
        # A flash changes the picture twice; a cut only once.
        if near.size and near.max() > 0.6 * change[n]:
            continue
        if n - last >= min_len and len(change) - n >= min_len:
            cuts.append(n)
            last = n
    return cuts


def run(session, job, progress, check):
    info, folder = job["params"]["info"], Path(job["params"]["folder"])
    folder.mkdir(parents=True, exist_ok=True)
    w, h = info["width"], info["height"]
    size = (WIDTH, max(2, round(WIDTH * h / w)))
    change, before = [], None
    limit = info["frames"] + 1000  # a little more than announced, never endless
    marks = {info["frames"] * k // 100: None for k in (30, 55, 80, 95)}
    for n, frame in enumerate(video.read(job["source"], info, 0, limit, size)):
        hsv = cv2.cvtColor(cv2.GaussianBlur(frame, (3, 3), 0), cv2.COLOR_RGB2HSV).astype(np.int16)
        if before is None:
            change.append(0.0)
        else:
            d = np.abs(hsv - before)
            d[..., 0] = np.minimum(d[..., 0], 180 - d[..., 0])
            # Hue means nothing in gray or dark areas.
            d[..., 0][np.minimum(hsv[..., 1], before[..., 1]) < 40] = 0
            change.append(float(d.mean(axis=(0, 1)).max()))
        before = hsv
        if n in marks:
            marks[n] = frame.copy()
        if n % 25 == 0:
            check()
            progress(min(n, info["frames"]), info["frames"])
    total = len(change)
    fps = float(video.Fraction(info["fps"]))
    bounds = [0, *find_cuts(np.array(change), max(2, round(fps * 0.5))), total]
    # Some old files give broken pictures unless they are read from the beginning.
    seek = True
    for n, frame in marks.items():
        if frame is not None and seek:
            try:
                again = next(video.read(job["source"], info, n, 1, size))
                seek = float(np.abs(again.astype(np.int16) - frame).mean()) < 3
            except JobError:
                seek = False
    result = folder / "scenes.json"
    tmp = result.with_suffix(".tmp")
    tmp.write_text(json.dumps({"frames": total, "bounds": bounds, "seek": seek}))
    os.replace(tmp, result)
    progress(1, 1)
    return result


def thumbnails(source, info, folder, frames, width=WIDTH):
    """Paths of small pictures of these frames. Existing pictures are used again."""
    folder = Path(folder) / f"thumbs-{width}"
    folder.mkdir(parents=True, exist_ok=True)
    out = {n: folder / f"{n}.jpg" for n in frames}
    todo = sorted(n for n, p in out.items() if not p.exists())
    size = (width, max(2, round(width * info["height"] / info["width"])))
    while todo:
        # Read neighbours in one go; far frames each need their own seek.
        run = [todo.pop(0)]
        while todo and todo[0] - run[-1] <= 25:
            run.append(todo.pop(0))
        want = set(run)
        for i, frame in enumerate(video.read(source, info, run[0], run[-1] - run[0] + 1, size)):
            if run[0] + i in want:
                tmp = folder / f"{run[0] + i}.tmp"
                Image.fromarray(frame).save(tmp, "JPEG", quality=85)
                os.replace(tmp, out[run[0] + i])
    return {n: str(p) for n, p in out.items() if p.exists()}


def ram_bytes(width, height, params=None):
    return width * height * 12 + 400 * 1024**2
