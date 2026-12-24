"""Restores photos scanned from old film negatives.

Old film loses one of its three colour layers first, and light gets in from the sides. The layer that is lost holds no picture
any more, or even an inverted one, so no colour slider can bring it back. This tool

1. finds the layer without a picture (broken_layer),
1b. removes dust, lines and grain (film_clean.py),
2. makes the light even from the middle to the sides, separately in each good layer,
3. builds the colours again from the real difference between the good layers, and from an estimate by the AI if there is one,
4. follows places the user marked: "this is white", "this is black", "this is skin", "this has that colour". Each mark has its own reach.

Everything is worked out on a small photo (Plan) and then used on the large one, so the preview shows what will be saved.
"""
import functools
import os

import cv2
import numpy as np
from PIL import Image

from ..core.imaging import load_image, save_result
from . import colorize, film_clean

NET = colorize.NET
STRIP = 512
SMALL = 1000
LAYERS = ("red", "green", "blue")
REACH = {"white": 0.3, "black": 0.3, "skin": 0.08, "color": 0.15}  # of a mark, as a part of the longest side
NOTE = "Restored from film. One colour layer may have been lost; its colours are estimates, not the verified original colours."


def _detail(x):
    return cv2.GaussianBlur(x, (0, 0), 1.5) - cv2.GaussianBlur(x, (0, 0), 14)


def broken_layer(small):
    """The number of the layer that shows another picture than the two others, or None. small: float RGB, 0 to 1."""
    d = [_detail(small[..., i]).ravel() for i in range(3)]
    if min(float(np.std(x)) for x in d) < 1e-6:
        return None
    r = np.corrcoef(d)
    for i in range(3):
        j, k = (n for n in range(3) if n != i)
        if max(r[i, j], r[i, k]) < 0.4 and r[j, k] > 0.7:
            return i
    return None


def _levels(x, even):
    """Black and white of one layer at every place, as two small maps."""
    h, w = x.shape
    size = (200, max(2, round(200 * h / w))) if w >= h else (max(2, round(200 * w / h)), 200)
    s = cv2.resize(x, size, interpolation=cv2.INTER_AREA)
    s = cv2.copyMakeBorder(s, 30, 30, 30, 30, cv2.BORDER_REFLECT_101)
    kernel = np.ones((31, 31), np.uint8)
    out = []
    for op, whole in ((cv2.erode, np.percentile(x, 0.8)), (cv2.dilate, np.percentile(x, 99.3))):
        f = cv2.GaussianBlur(op(s, kernel), (0, 0), 20)[30:-30, 30:-30]
        out.append((even * f + (1 - even) * whole).astype(np.float32))
    return out


def _part(small_map, h, w, y0, y1):
    """Rows y0 to y1 of a small map enlarged to h x w."""
    sh, sw = small_map.shape[:2]
    xs = ((np.arange(w, dtype=np.float32) + 0.5) * sw / w - 0.5)
    ys = ((np.arange(y0, y1, dtype=np.float32) + 0.5) * sh / h - 0.5)
    return cv2.remap(small_map, *np.meshgrid(xs, ys), cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)


class Plan:
    """What to do with a photo, from its small version. ab: the estimate of the AI for picture(), or None."""

    def __init__(self, rgb, p, ab=None, boxes=()):
        self.p = p
        x = rgb.astype(np.float32) / 255
        named = p["layer"]
        self.lost = broken_layer(x) if named == "auto" else LAYERS.index(named) if named in LAYERS else None
        self.good = [i for i in range(3) if i != self.lost]
        self.levels = {i: _levels(x[..., i], p["even"]) for i in self.good}
        lab = self._lab(x, 0, x.shape[0], x.shape[0])
        net = cv2.resize(lab, (NET, NET), interpolation=cv2.INTER_AREA)
        light, own = net[..., 0], net[..., 1:]
        # What is bright is mostly white: its usual tint is a fault of the film, more so in bright places.
        bright = light >= np.percentile(light, 75)
        cast = np.median(own[bright], 0)
        new = own - cast * (0.35 + 0.65 * light[..., None] / 100)
        if self.lost is not None:
            new = cv2.GaussianBlur(new.astype(np.float32), (0, 0), 2)
        if ab is not None and p["ai"]:
            ai = p["ai"]
            guess = colorize.revive_colors(ab, light, 0.6)
            # With a lost layer only one direction of colour is real. The other one comes from the AI.
            new = new + guess * ai * 0.65 if self.lost is not None else new * (1 - ai) + guess * ai
        if self.lost is not None:
            # The fault differs from place to place, so the tint of what is bright is also taken out nearby. A pale blue sky
            # suffers from this; the user can mark it.
            white = np.interp(light, [70, 88], [0, 1]).astype(np.float32)
            near = cv2.GaussianBlur(white, (0, 0), 45)[..., None] + 0.02
            tint = cv2.GaussianBlur((new * white[..., None]).astype(np.float32), (0, 0), 45) / near
            new = new - 0.8 * tint * np.interp(light, [35, 88], [0, 1])[..., None]
        level = np.interp(light, [0, 12, 84, 98], [0.3, 1, 1, 0.35])[..., None]
        new = new * level
        if p["skin"] and boxes:
            new = colorize.natural_skin(new, light, boxes, p["skin"])
        new = new * p["strength"]
        new[..., 1] += p["warmth"] * 12
        # A photo with all layers keeps its own fine colours and gets the difference; else the colours are only this map.
        self.map = (new - own if self.lost is None else new).astype(np.float32)
        middle = float(np.clip(np.median(light), 25, 75))
        self.curve = np.interp(np.arange(0, 100.5, 0.5), [0, middle, 100],
                               [0, middle + (52 - middle) * 0.35, 100]) if p["contrast"] else np.arange(0, 100.5, 0.5)
        k = p["contrast"]
        self.curve = (self.curve + k * 9 * np.sin(2 * np.pi * (self.curve / 100 - 0.5))).clip(0, 100).astype(np.float32)
        self.points = []
        if p["points"]:
            done = self._color(x, 0, x.shape[0], x.shape[0])
            h, w = done.shape[:2]
            r = max(2, round(max(h, w) / 170))
            for q in p["points"]:
                cx, cy = int(np.clip(q["x"] * w, 0, w - 1)), int(np.clip(q["y"] * h, 0, h - 1))
                here = np.median(done[max(0, cy - r):cy + r + 1, max(0, cx - r):cx + r + 1].reshape(-1, 3), 0)
                self.points.append((q["x"], q["y"], here, self._target(q, here) - here, q.get("size") or REACH[q["kind"]]))

    @staticmethod
    def _target(q, here):
        light = float(here[0])
        if q["kind"] == "white":
            return np.float32([max(light, light * 0.7 + 92 * 0.3), 0, 0])  # folds in white cloth stay
        if q["kind"] == "black":
            return np.float32([min(light, 9), 0, 0])
        if q["kind"] == "skin":
            k = np.interp(light, [10, 35, 60, 80, 97], [12, 25, 30, 28, 18])
            return np.float32([light, 0.68 * k, 0.73 * k])
        color = np.float32([[[int(q["color"][j:j + 2], 16) / 255 for j in (1, 3, 5)]]])
        tl, a, b = cv2.cvtColor(color, cv2.COLOR_RGB2LAB)[0, 0]
        light = min(light, max(tl, 88))  # pure white cannot show a colour
        room = min(max(min(light / max(tl, 1), (100 - light) / max(100 - tl, 1)), 0.35), 1)  # little in shadows and highlights
        return np.float32([light, a * room, b * room])

    def _lab(self, x, y0, y1, h):
        """Rows y0 to y1 with even light, as Lab. x: only these rows, float RGB."""
        w = x.shape[1]
        out = np.empty_like(x)
        for i in self.good:
            lo, hi = (_part(m, h, w, y0, y1) for m in self.levels[i])
            out[..., i] = ((x[..., i] - lo) / np.maximum(hi - lo, 0.2)).clip(0, 1)
        if self.lost is not None:
            out[..., self.lost] = (out[..., self.good[0]] + out[..., self.good[1]]) / 2
        return cv2.cvtColor(out, cv2.COLOR_RGB2LAB)

    def _color(self, x, y0, y1, h):
        lab = self._lab(x, y0, y1, h)
        more = _part(self.map, h, x.shape[1], y0, y1)
        lab[..., 1:] = more if self.lost is not None else lab[..., 1:] + more
        at = lab[..., 0].clip(0, 100) * 2
        lab[..., 0] = np.interp(at, np.arange(201), self.curve)
        return lab

    def _marked(self, lab, y0, y1, h):
        """Moves the colours like those of the marked places, more so when they are near."""
        if not self.points:
            return lab
        w = lab.shape[1]
        long = max(h, w)
        xx = ((np.arange(w, dtype=np.float32) + 0.5) / long)[None]
        yy = ((np.arange(y0, y1, dtype=np.float32) + 0.5) / long)[:, None]
        total, move = np.full(lab.shape[:2], 0.25, np.float32), np.zeros_like(lab)
        reach = np.zeros(lab.shape[:2], np.float32)
        for px, py, here, by, size in self.points:
            far = (xx - px * w / long) ** 2 + (yy - py * h / long) ** 2
            unlike = ((lab[..., 0] - here[0]) / 17) ** 2 + ((lab[..., 1] - here[1]) ** 2 + (lab[..., 2] - here[2]) ** 2) / 15 ** 2
            m = np.exp(-0.5 * (unlike + far / size ** 2)).astype(np.float32)
            total += m ** 2
            reach = np.maximum(reach, m)
            move += (m ** 2)[..., None] * by
        move *= (1.25 / total)[..., None]
        lab += move * (reach ** 0.25)[..., None]
        lab[..., 0] = lab[..., 0].clip(0, 100)
        return lab

    def apply(self, rgb, progress=lambda done, total: None, check=lambda: None):
        h = rgb.shape[0]
        out = np.empty_like(rgb)
        for y in range(0, h, STRIP):
            end = min(h, y + STRIP)
            lab = self._marked(self._color(rgb[y:end].astype(np.float32) / 255, y, end, h), y, end, h)
            out[y:end] = (cv2.cvtColor(lab, cv2.COLOR_LAB2RGB).clip(0, 1) * 255).round()
            check()
            progress(end, h)
        return out


PLAIN = {"layer": "auto", "even": 0.75, "ai": 0, "skin": 0, "strength": 0, "warmth": 0, "contrast": 0, "points": [],
         "dust": 0, "lines": 0, "grain": 0}


def picture(small, layer="auto"):
    """The gray photo with even light that the AI gets to see. It does not depend on other settings, so it is asked once."""
    return Plan(small, {**PLAIN, "layer": layer}).apply(small)


def _kept_file(folder, source, layer):
    path = colorize.kept_file(folder, source)
    return path.with_name(f"{path.stem}-film-{layer}.npy")


def kept(folder, source, layer):
    """What the AI saw in this film, or None."""
    try:
        ab = np.load(_kept_file(folder, source, layer), allow_pickle=False)
        return ab.astype(np.float32) if ab.shape == (NET, NET, 2) else None
    except (OSError, ValueError, EOFError):
        return None


@functools.lru_cache(maxsize=2)
def _seen(path, _, layer):
    """The small photo, the gray picture of it, the faces and the lost layer. Kept, because every slider needs them."""
    small = colorize.small_photo(path, SMALL)[0]
    gray = picture(small, layer)
    lost = LAYERS.index(layer) if layer in LAYERS else broken_layer(small / np.float32(255)) if layer == "auto" else None
    return small, gray, colorize.face_boxes(gray), lost


def seen(path, layer):
    return _seen(str(path), os.stat(path).st_mtime_ns, layer)


@functools.lru_cache(maxsize=1)
def _damage(path, _, layer, lost):
    work = colorize.small_photo(path, film_clean.WORK)[0]
    return film_clean.Damage(work, picture(work, "none" if lost is None else LAYERS[lost]), lost)


@functools.lru_cache(maxsize=3)
def _cleaned(path, time, layer, lost, dust, lines):
    """The small photo without dust and lines, and what removes them from the large one."""
    small = colorize.small_photo(path, SMALL)[0]
    if not dust and not lines:
        return small, None
    damage = _damage(path, time, layer, lost)
    cleaner = film_clean.Cleaner(damage, dust, lines, _part)
    work = cleaner.apply(damage.rgb, 0, damage.rgb.shape[0])
    return cv2.resize(work, (small.shape[1], small.shape[0]), interpolation=cv2.INTER_AREA), cleaner


def cleaned(path, p, lost):
    return _cleaned(str(path), os.stat(path).st_mtime_ns, p["layer"], lost, p["dust"], p["lines"])


@functools.lru_cache(maxsize=2)
def _smooth(path, time, layer, lost, dust, lines, strength):
    return film_clean.smooth(_cleaned(path, time, layer, lost, dust, lines)[0], strength, lost)


def estimate(session, gray):
    for way in (1.0, 1.5, 2.0):  # the model gives up on some photos, see colorize.py
        ab = colorize.estimate(session, gray, way)
        if not colorize.is_weak(ab):
            break
    return ab


def run(session, job, progress, check):
    p, folder = job["params"], job.get("colors")
    progress(0, 10)
    _, gray, boxes, lost = seen(job["source"], p["layer"])
    check()
    small, cleaner = cleaned(job["source"], p, lost)
    named = {**p, "layer": "none" if lost is None else LAYERS[lost]}
    check()
    ab = None
    if p["ai"]:
        ab = kept(folder, job["source"], p["layer"]) if folder else None
        if ab is None:
            ab = estimate(session, gray)
            if folder:
                path = _kept_file(folder, job["source"], p["layer"])
                colorize.write(path, ab)
    check()
    progress(5, 10)
    rgb = load_image(job["source"])
    if cleaner:
        rgb = np.array(rgb)
        for y in range(0, len(rgb), STRIP):
            rgb[y:y + STRIP] = cleaner.apply(rgb[y:y + STRIP], y, len(rgb))
            check()
    rgb = film_clean.smooth(rgb, p["grain"], lost, lambda done, total: progress(5 + 3 * done / total, 10), check)
    out = Plan(small, named, ab, boxes).apply(rgb, lambda done, total: progress(8 + 2 * done / total, 10), check)
    return save_result(Image.fromarray(out), job["out_dir"], job["source"], "film", f"job-{job['id']}", NOTE)


def preview(folder, path, p, marks=False):
    """The photo with these settings, and what was found: the lost layer and whether the AI already looked at it.
    marks: shows in red what is removed as dust."""
    _, _, boxes, lost = seen(path, p["layer"])
    small, cleaner = cleaned(path, p, lost)
    ab = kept(folder, path, p["layer"]) if folder else None
    name = None if lost is None else LAYERS[lost]
    calm = _smooth(str(path), os.stat(path).st_mtime_ns, p["layer"], lost, p["dust"], p["lines"], p["grain"])
    out = Plan(small, {**p, "layer": name or "none"}, ab, boxes).apply(calm)
    if marks and cleaner:
        h, w = out.shape[:2]
        out[cv2.resize(cleaner.mask, (w, h), interpolation=cv2.INTER_AREA) > 0] = (255, 40, 40)
    return out, {"lost": name, "ai_ready": ab is not None}


def models(params):
    return ["ddcolor-tiny-fp16"] if params["ai"] else []


def ram_bytes(width, height):
    return width * height * 13 + 1800 * 1024**2


def ram_bytes_kept(width, height):
    """Without the model."""
    return width * height * 13 + 700 * 1024**2
