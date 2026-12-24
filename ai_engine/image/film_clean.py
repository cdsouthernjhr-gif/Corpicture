"""Removes dust, hairs, straight lines and grain from scans of film.

Dust on a negative is lighter than its surroundings in every colour layer. Where one layer has lost its picture, dust still
shows in it while the scene does not, so the two are easy to tell apart. The network for cracks (scratches.py) finds the rest.

Everything is found on a photo of at most WORK pixels and used on the large one, so the preview shows what will be removed.
"""
import cv2
import numpy as np

from . import scratches

WORK = 2000


def _odd(x):
    return max(3, int(round(x)) | 1)


def specks(x, lost):
    """How far each place is above its surroundings, in units of the grain there. x: float RGB."""
    k = max(x.shape[:2]) / WORK
    around = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (_odd(13 * k), _odd(13 * k)))
    found = []
    for i in range(3):
        c = cv2.GaussianBlur(x[..., i], (0, 0), 0.8)
        top = c - cv2.morphologyEx(c, cv2.MORPH_OPEN, around)
        found.append(top / (cv2.GaussianBlur(np.minimum(top, np.percentile(top, 97)), (0, 0), max(4, 25 * k)) + 0.004))
    if lost is None:
        return np.minimum(np.minimum(found[0], found[1]), found[2])
    a, b = (found[i] for i in range(3) if i != lost)
    return np.sqrt(found[lost] * (a + b) / 2)


def _lines(g, across):
    """Faint straight lines of one layer. Strong, short ones belong to the scene and are left alone."""
    if across:
        found, share = _lines(g.T.copy(), False)
        return found.T, share
    k = max(g.shape) / WORK
    d = g - cv2.GaussianBlur(g, (0, 0), max(1.5, 4 * k), sigmaY=0.01)
    usual = float(np.median(np.abs(d))) + 1e-6
    s = cv2.blur(np.clip(d, -3 * usual, 3 * usual), (1, _odd(g.shape[0] * 0.3)))
    q = float(np.median(np.abs(s))) + 1e-6
    # A line on the same column from top to bottom is a scratch, even a strong one. Edges of the scene do not go on that long.
    out = s * np.exp(-((s / (6 * q)) ** 2))
    long = np.maximum((s > usual * 0.7).mean(0), (s < -usual * 0.7).mean(0)) > 0.9
    for c in np.flatnonzero(long)[:200]:
        near = g[:, max(0, c - 6):c + 7]  # the median of the surroundings does not contain the line itself
        out[:, c] = cv2.blur((g[:, c] - np.median(near, 1))[:, None], (1, _odd(g.shape[0] * 0.3)))[:, 0]
    return out, q / usual


class Damage:
    """What may be damage in a photo of at most WORK pixels. gray: the same photo as a normal gray picture (RGB)."""

    def __init__(self, rgb, gray, lost):
        self.rgb = rgb
        x = rgb.astype(np.float32) / 255
        h, w = x.shape[:2]
        self.score = specks(x, lost)
        self.crack = cv2.resize(scratches.chance(gray), (w, h))
        self.features = scratches.features(gray, (h, w))
        # Lines go one way only: the way in which more of the fine differences hang together.
        ways = [[_lines(x[..., i], across) for i in range(3)] for across in (False, True)]
        best = max(ways, key=lambda way: sum(share for _, share in way))
        self.lines = np.dstack([found for found, _ in best]).astype(np.float32)

    def mask(self, dust):
        """1 where damage is, 0 elsewhere."""
        if not dust:
            return np.zeros(self.score.shape, np.uint8)
        found = (self.score > 5.2 - 3.2 * dust) | (self.crack > 0.95 - 0.7 * dust)
        n, labels, stats, _ = cv2.connectedComponentsWithStats(found.astype(np.uint8), connectivity=8)
        # The light in an eye is no dust.
        inside = np.bincount(labels[self.features], minlength=n)
        keep = (stats[:, 4] >= 4) & (inside < 0.3 * stats[:, 4])
        keep[0] = False
        return cv2.dilate(keep[labels].astype(np.uint8), np.ones((5, 5), np.uint8))


class Cleaner:
    """Removes the damage with these settings from the same photo at any size. part: enlarges rows of a map."""

    def __init__(self, damage, dust, lines, part):
        self.part, self.lines = part, damage.lines * lines if lines else None
        self.mask = damage.mask(dust)
        self.fill = cv2.inpaint(damage.rgb, self.mask, 4, cv2.INPAINT_TELEA).astype(np.float32) if self.mask.any() else None

    def apply(self, rows, y0, h):
        """rows: the rows of the photo from y0 on, uint8; h: the height of the whole photo."""
        if self.fill is None and self.lines is None:
            return rows
        w, y1 = rows.shape[1], y0 + rows.shape[0]
        x = rows.astype(np.float32)
        if self.fill is not None:
            m = self.part(self.mask.astype(np.float32), h, w, y0, y1)[..., None]
            if m.any():
                x += m * (self.part(self.fill, h, w, y0, y1) - x)
        if self.lines is not None:
            x -= 255 * self.part(self.lines, h, w, y0, y1)
        return x.clip(0, 255).round().astype(np.uint8)


def grain(rgb):
    """The usual strength of the grain in each layer, in steps of 0 to 255. Taken from up to 1500 x 1500 pixels."""
    h, w = rgb.shape[:2]
    y, x = max(0, h // 2 - 750), max(0, w // 2 - 750)
    c = rgb[y:y + 1500, x:x + 1500].astype(np.float32)
    return [float(np.median(np.abs(c[..., i] - cv2.GaussianBlur(c[..., i], (0, 0), 1.5)))) / 0.6745 for i in range(3)]


def smooth(rgb, strength, lost=None, progress=lambda done, total: None, check=lambda: None):
    """Less grain, edges stay. The strength follows the grain that is really there."""
    if not strength:
        return rgb
    h, usual, edge, step = rgb.shape[0], grain(rgb), 16, 512
    out = rgb.copy()
    for y in range(0, h, step):
        a, b, end = max(0, y - edge), min(h, y + step + edge), min(h, y + step)
        for i in range(3):
            if i != lost and usual[i] > 0.3:
                clean = cv2.fastNlMeansDenoising(rgb[a:b, :, i].copy(), None, 2.4 * strength * usual[i], 5, 13)
                out[y:end, :, i] = clean[y - a:end - a]
        check()
        progress(end, h)
    return out
