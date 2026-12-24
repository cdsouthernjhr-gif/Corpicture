"""Colour for black-and-white photos (DDColor).

The model gives up on some photos, above all pale and blurred ones: it answers with gray. The same photo a bit darker, or with
more contrast, does get colours. So the AI looks at the photo in several WAYS and the user chooses. The answers are kept, so
versions and settings can be tried at once, without the AI.
"""
import functools
import hashlib
import os
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

from ..core.errors import JobError
from ..core.imaging import load_image, save_result

NET = 512
STRIP = 512  # rows converted at a time, so large photos do not fill the memory
KEEP = 30  # photos; each needs 4 MB
WAYS = (1.0, 1.5, 2.0, "contrast")  # as it is, darker (gamma), much darker, more contrast in each part
WEAK = 4  # less colour than this, in Lab units, cannot be seen


def estimate(session, rgb, way=1.0):
    """The two colour channels of Lab, NET x NET."""
    # The model sees lightness only, so faded or sepia prints work too.
    small = cv2.resize(rgb, (NET, NET), interpolation=cv2.INTER_AREA).astype(np.float32) / 255
    light = cv2.cvtColor(small, cv2.COLOR_RGB2LAB)
    light[..., 1:] = 0
    gray = cv2.cvtColor(light, cv2.COLOR_LAB2RGB)
    if way == "contrast":
        level = cv2.createCLAHE(2.0, (4, 4)).apply((gray[..., 0].clip(0, 1) * 255).round().astype(np.uint8))
        gray = np.repeat(level[..., None].astype(np.float32) / 255, 3, 2)
    elif way != 1:
        gray = gray.clip(0, 1) ** np.float32(way)
    ab = session.run(None, {"input": gray.transpose(2, 0, 1)[None]})[0][0].transpose(1, 2, 0)
    if not np.isfinite(ab).all():
        raise JobError("The AI model gave no usable colors on this processor.", "MODEL_FAILED")
    return ab.astype(np.float32)


def is_weak(ab):
    return float(np.percentile(np.hypot(ab[..., 0], ab[..., 1]), 90)) < WEAK


def usable(estimates):
    """The numbers of the versions with colours. The first one is used when the user did not choose."""
    return [i for i, ab in enumerate(estimates) if not is_weak(ab)]


def choose(estimates, version):
    good = usable(estimates)
    if not good:
        raise JobError("The AI found almost no colors in this photo, so no result was saved.", "NO_COLORS")
    return estimates[version if version in good else good[0]]


def adjust(ab, p):
    if p["saturation"]:
        # Weak colors change more than strong ones, so skin does not turn orange.
        chroma = np.hypot(ab[..., 0], ab[..., 1])[..., None]
        ab = ab * (1 + p["saturation"] * np.clip(1 - chroma / 70, 0.15, 1))
    ab = ab * p["strength"]
    ab[..., 1] += p["warmth"] * 12  # blue to yellow
    return ab


def paint(rgb, ab, check=lambda: None):
    """The photo with its own light and these colours."""
    h, w = rgb.shape[:2]
    ab = cv2.resize(ab.astype(np.float32), (w, h), interpolation=cv2.INTER_LINEAR)
    out = np.empty_like(rgb)
    for y in range(0, h, STRIP):
        lab = cv2.cvtColor(rgb[y:y + STRIP].astype(np.float32) / 255, cv2.COLOR_RGB2LAB)
        lab[..., 1:] = ab[y:y + STRIP]
        out[y:y + STRIP] = (cv2.cvtColor(lab, cv2.COLOR_LAB2RGB).clip(0, 1) * 255).round()
        check()
    return out


def _name(text):
    return hashlib.sha256(text.encode()).hexdigest()[:24]


def kept_file(folder, source):
    """Where the estimate for this photo is kept: a name for the place of the photo and one for its content."""
    facts = os.stat(source)
    return Path(folder) / f"{_name(str(Path(source).resolve()))}-{_name(f'{facts.st_size}|{facts.st_mtime_ns}')}.npy"


def kept(folder, source):
    """The estimates made before, one for each way, or None."""
    try:
        ab = np.load(kept_file(folder, source), allow_pickle=False)
        return ab.astype(np.float32) if ab.shape == (len(WAYS), NET, NET, 2) else None
    except (OSError, ValueError, EOFError):
        return None


def keep(folder, source, ab):
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    path = kept_file(folder, source)
    drop(folder, source)  # of an earlier photo in this place
    part = path.with_suffix(".part")
    with open(part, "wb") as f:
        np.save(f, ab.astype(np.float16))
    os.replace(part, path)
    for old in sorted(folder.glob("*.npy"), key=lambda p: p.stat().st_mtime)[:-KEEP]:
        old.unlink(missing_ok=True)


def drop(folder, source):
    """Deletes what was kept about this photo, also when the photo has changed or is gone."""
    for old in Path(folder).glob(f"{_name(str(Path(source).resolve()))}-*"):
        try:
            old.unlink(missing_ok=True)
        except OSError:
            pass  # still being read; old estimates make room for new ones by themselves


def run(session, job, progress, check):
    rgb = load_image(job["source"])
    p, folder = job["params"], job.get("colors")
    steps = len(WAYS) + 1
    progress(0, steps)
    found = kept(folder, job["source"]) if folder else None
    if found is None:
        found = []
        for way in WAYS:
            found.append(estimate(session, rgb, way))
            check()
            progress(len(found), steps)
            if not folder and not is_weak(found[-1]) and len(found) > (p.get("version") or 0):
                break  # nobody can choose another version later
        if folder and usable(found):
            keep(folder, job["source"], np.stack(found))
    ab = choose(found, p.get("version"))
    progress(len(WAYS), steps)
    out = paint(rgb, adjust(ab, p), check)
    path = save_result(Image.fromarray(out), job["out_dir"], job["source"], "color", f"job-{job['id']}",
                       "Colours were estimated by AI (DDColor). They are not the verified original colours.")
    progress(steps, steps)
    return path


@functools.lru_cache(maxsize=2)
def _small(path, _, longest):
    rgb = load_image(path)
    scale = min(1.0, longest / max(rgb.shape[:2]))
    return (cv2.resize(rgb, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA) if scale < 1 else rgb), scale


def small_photo(path, longest=1200):
    """The photo at the size of a preview, and its scale. Kept, because every move of a slider needs it."""
    rgb, scale = _small(str(path), os.stat(path).st_mtime_ns, longest)
    return rgb, scale


def preview(folder, path, p):
    """The photo with these settings, or None if the AI has not looked at it yet."""
    found = kept(folder, path)
    return None if found is None else paint(small_photo(path)[0], adjust(choose(found, p.get("version")), p))


def versions(folder, path):
    """Small pictures of all versions the user can choose from: number and photo."""
    found = kept(folder, path)
    if found is None:
        return []
    rgb = small_photo(path)[0]
    scale = min(1.0, 240 / max(rgb.shape[:2]))
    rgb = cv2.resize(rgb, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA)
    return [(i, paint(rgb, found[i] * 0.8)) for i in usable(found)]


def ram_bytes(width, height):
    return width * height * 24 + 1600 * 1024**2


def ram_bytes_kept(width, height):
    """Without the model."""
    return width * height * 24 + 200 * 1024**2
