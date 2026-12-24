"""Colour for black-and-white photos (DDColor).

The model gives up on some photos, above all pale and blurred ones: it answers with gray. The same photo a bit darker, or with
more contrast, does get colours. So the AI looks at the photo in several WAYS and the user chooses. The answers are kept, so
versions and settings can be tried at once, without the AI.

Colours on a faded photo look faded too, however strong they are: the light of the photo itself is flat. "revive" gives it black,
white and contrast again, and "skin" gives a face a natural colour where the AI left it gray or gave it an odd one.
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
from . import faces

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


def _light(rgb):
    return cv2.cvtColor(rgb.astype(np.float32) / 255, cv2.COLOR_RGB2LAB)[..., 0]


def small_light(rgb):
    return _light(cv2.resize(rgb, (NET, NET), interpolation=cv2.INTER_AREA))


def revive_light(rgb, small, amount):
    """The light of the photo (Lab, 0 to 100) with real black and white and more contrast."""
    lo, hi = np.percentile(small, [0.5, 99.5])  # of the small photo, so a preview and the result are the same
    lo, hi = min(lo, 30), max(hi, 70)
    middle = np.median(((small - lo) / (hi - lo)).clip(0, 1)).clip(0.05, 0.95)
    gamma = float(np.clip(np.log(0.47) / np.log(middle), 0.75, 1.5))  # the middle gray in the middle, within reason
    old = _light(np.repeat(np.arange(256, dtype=np.uint8)[None, :, None], 3, 2))[0]  # of every gray an 8-bit photo can have
    new = ((old - lo) / (hi - lo)).clip(0, 1) ** gamma
    new = (new + 0.05 * np.sin(2 * np.pi * (new - 0.5))).clip(0, 1)
    gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)
    local = cv2.createCLAHE(1.5, (4, 4)).apply((new * 255).round().astype(np.uint8)[gray])
    mixed = ((1 - amount) * old + amount * (4 + 91 * 0.7 * new)).astype(np.float32)
    out = mixed[gray]
    out += local * np.float32(amount * 91 * 0.3 / 255)
    return out


def revive_colors(ab, small, amount):
    """Weak colours up to a usual strength, very strong ones not further, and white and black without a tint."""
    chroma = np.hypot(ab[..., 0], ab[..., 1])
    more = 1 + amount * (np.clip(24 / max(float(np.percentile(chroma, 75)), 1), 1, 2.2) - 1)
    new = chroma * more
    new = np.where(new > 34, np.maximum(34 + (new - 34) * 0.4, chroma * (1 - amount)), new)
    lo, hi = np.percentile(small, [0.5, 99.5])
    level = (small - lo) / max(hi - lo, 1)
    plain = np.interp(level, [0, 0.25, 0.86, 0.98], [0.75, 0, 0, 0.7]) * amount
    return (ab * (new * (1 - plain) / np.maximum(chroma, 1e-3))[..., None]).astype(np.float32)


def natural_skin(ab, small, boxes, amount):
    """Pulls the colours of the faces (boxes as parts of the photo, 0 to 1) towards skin. Good ones hardly change."""
    yy, xx = np.mgrid[:NET, :NET].astype(np.float32)
    out = ab.copy()
    for x, y, w, h in (np.array(b, np.float32) * NET for b in boxes):
        cx, cy = x + w / 2, y + h / 2
        part = (slice(max(int(cy - h * 0.2), 0), max(int(cy + h * 0.3), 1)), slice(max(int(cx - w * 0.25), 0), max(int(cx + w * 0.25), 1)))
        if not small[part].size:
            continue
        a, b = np.median(ab[part].reshape(-1, 2), 0)
        hue, chroma = np.degrees(np.arctan2(b, a)), np.hypot(a, b)
        wrong = max(np.interp(abs(hue - 48), [12, 30], [0, 1]), np.interp(chroma, [10, 18], [1, 0]), np.interp(chroma, [34, 45], [0, 1]))
        middle = np.median(small[part])
        away = np.sqrt(((xx - cx) / (w * 0.62)) ** 2 + ((yy - cy) / (h * 0.62)) ** 2)
        mask = ((1.12 - away) / 0.3).clip(0, 1) * ((small - (middle - 38)) / 16).clip(0, 1)  # not the hair
        mask = cv2.GaussianBlur(mask.astype(np.float32), (0, 0), 2.5)[..., None] * amount * (0.15 + 0.85 * wrong)
        strength = np.interp(small, [10, 35, 60, 80, 97], [12, 25, 30, 30, 21])
        want = np.stack([strength * 0.68, strength * 0.73], -1)
        out = out * (1 - mask) + want * mask
    return out.astype(np.float32)


def finish(rgb, ab, p, boxes, check=lambda: None):
    """The photo in colour with all settings."""
    revive, skin = p.get("revive") or 0, p.get("skin") or 0
    small = small_light(rgb) if revive or skin else None
    if revive:
        ab = revive_colors(ab, small, revive)
    if skin and boxes:
        ab = natural_skin(ab, small, boxes, skin)
    ab = adjust(ab, p)
    return paint(rgb, ab, check, revive_light(rgb, small, revive) if revive else None)


def face_boxes(rgb):
    h, w = rgb.shape[:2]
    return [[v / s for v, s in zip(f["box"], (w, h, w, h))] for f in faces.detect(rgb)]


def paint(rgb, ab, check=lambda: None, light=None):
    """The photo with its own light, or this one, and these colours."""
    h, w = rgb.shape[:2]
    ab = cv2.resize(ab.astype(np.float32), (w, h), interpolation=cv2.INTER_LINEAR)
    out = np.empty_like(rgb)
    for y in range(0, h, STRIP):
        lab = cv2.cvtColor(rgb[y:y + STRIP].astype(np.float32) / 255, cv2.COLOR_RGB2LAB)
        lab[..., 1:] = ab[y:y + STRIP]
        if light is not None:
            lab[..., 0] = light[y:y + STRIP]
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
    write(kept_file(folder, source), ab)


def write(path, ab):
    """Keeps an estimate, instead of those of an earlier photo in the same place."""
    folder = path.parent
    folder.mkdir(parents=True, exist_ok=True)
    place, content = path.stem.split("-")[:2]
    for old in folder.glob(f"{place}-*"):
        if not old.name.startswith(f"{place}-{content}"):
            old.unlink(missing_ok=True)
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
    out = finish(rgb, ab, p, face_boxes(rgb) if p.get("skin") else [], check)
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
    if found is None:
        return None
    return finish(small_photo(path)[0], choose(found, p.get("version")), p, _faces(str(path), os.stat(path).st_mtime_ns) if p.get("skin") else [])


@functools.lru_cache(maxsize=4)
def _faces(path, _):
    return face_boxes(small_photo(path)[0])


def versions(folder, path):
    """Small pictures of all versions the user can choose from: number and photo."""
    found = kept(folder, path)
    if found is None:
        return []
    rgb = small_photo(path)[0]
    scale = min(1.0, 240 / max(rgb.shape[:2]))
    rgb = cv2.resize(rgb, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA)
    p, boxes = {"strength": 1, "saturation": 0, "warmth": 0, "revive": 0.7, "skin": 0.7}, _faces(str(path), os.stat(path).st_mtime_ns)
    return [(i, finish(rgb, found[i], p, boxes)) for i in usable(found)]


def ram_bytes(width, height):
    return width * height * 32 + 1600 * 1024**2


def ram_bytes_kept(width, height):
    """Without the model."""
    return width * height * 32 + 200 * 1024**2
