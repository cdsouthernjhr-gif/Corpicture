"""Makes damage like that of old prints on an undamaged photo, together with a mask of where it is."""
import cv2
import numpy as np


def _wobble(r, n, rough):
    """A line that turns slowly and also shakes."""
    slow = np.interp(np.arange(n), np.linspace(0, n, max(2, n // 6 + 2)), r.normal(0, rough, max(2, n // 6 + 2)))
    return slow + r.normal(0, rough * 0.8, n)


def _crack(m, r, x, y, angle, length, width, rough, k, depth=0):
    """One crack with branches, drawn k times larger."""
    h, w = m.shape[0] / k, m.shape[1] / k
    step = r.uniform(3, 8)
    for turn in _wobble(r, max(2, int(length / step)), rough):
        a = angle + turn
        width = float(np.clip(width + r.normal(0, 0.3), 0.6, 6))
        x2, y2 = x + step * np.cos(a), y + step * np.sin(a)
        if r.random() > 0.05:  # sometimes the print holds for a moment
            cv2.line(m, (int(x * k), int(y * k)), (int(x2 * k), int(y2 * k)), 255, max(1, round(width * k)))
        if depth < 3 and r.random() < 0.05:
            _crack(m, r, x2, y2, a + r.choice([-1, 1]) * r.uniform(0.4, 1.5), length * r.uniform(0.2, 0.6), width * 0.75, rough, k, depth + 1)
        x, y = x2, y2
        if not (-20 < x < w + 20 and -20 < y < h + 20):
            return


def _hole(m, r, k):
    """A piece of the surface that came off, often at the edge."""
    h, w = m.shape
    size = r.uniform(5, 45) * k
    cx, cy = r.uniform(0, w), r.uniform(0, h)
    if r.random() < 0.5:
        cx, cy = [(0, cy), (w, cy), (cx, 0), (cx, h)][r.integers(4)]
    n = int(r.integers(8, 28))
    t = np.sort(r.uniform(0, 2 * np.pi, n))
    d = size * r.uniform(0.35, 1, n)
    stretch = r.uniform(0.4, 1)
    cv2.fillPoly(m, [np.stack([cx + d * np.cos(t), cy + d * np.sin(t) * stretch], 1).astype(np.int32)], 255)


def damage(rgb, r):
    """rgb: uint8 photo. r: numpy random generator. Returns the damaged photo and a bool mask."""
    h, w = rgb.shape[:2]
    k, total, out = 3, np.zeros((h, w), bool), rgb.astype(np.float32)
    kinds = []
    if r.random() < 0.7:
        kinds += ["cracks"] * int(r.integers(1, 4))
    if r.random() < 0.45:
        kinds += ["scratches"] * int(r.integers(1, 3))
    if r.random() < 0.3:
        kinds += ["holes"]
    if r.random() < 0.35:
        kinds += ["dust"]
    if r.random() < 0.15:
        kinds += ["fold"]
    white = np.percentile(rgb.reshape(-1, 3), r.uniform(85, 99.5), 0)
    for kind in kinds:
        m = np.zeros((h * k, w * k), np.uint8)
        if kind == "cracks":
            for _ in range(int(r.integers(1, 6))):
                _crack(m, r, r.uniform(0, w), r.uniform(0, h), r.uniform(0, 6.3), r.uniform(20, 1.2 * max(h, w)), r.uniform(0.7, 3.5), r.uniform(0.1, 0.5), k)
        elif kind == "scratches":
            a = r.uniform(0, np.pi)
            for _ in range(int(r.integers(1, 9))):
                _crack(m, r, r.uniform(0, w), r.uniform(0, h), a + r.normal(0, 0.25), r.uniform(10, 200), r.uniform(0.5, 1.6), 0.03, k, 3)
        elif kind == "holes":
            for _ in range(int(r.integers(1, 5))):
                _hole(m, r, k)
        elif kind == "dust":
            for _ in range(int(r.integers(5, 60))):
                c = (int(r.uniform(0, w * k)), int(r.uniform(0, h * k)))
                cv2.ellipse(m, c, (max(1, round(k * r.uniform(0.5, 2.2))), max(1, round(k * r.uniform(0.4, 1.4)))), r.uniform(0, 180), 0, 360, 255, -1)
        else:
            _crack(m, r, r.uniform(0, w), 0 if r.random() < 0.5 else r.uniform(0, h), r.uniform(0, 6.3), 2 * max(h, w), r.uniform(2, 5), 0.05, k, 2)
        cover = cv2.resize(m, (w, h), interpolation=cv2.INTER_AREA).astype(np.float32) / 255
        if kind == "fold":
            cover = cv2.GaussianBlur(cover, (0, 0), r.uniform(0.7, 2))
        grain = cv2.GaussianBlur(r.normal(0, 1, (h, w)).astype(np.float32), (0, 0), r.uniform(0.6, 2)) * r.uniform(1, 3)
        strength = np.clip(r.uniform(0.45, 1.05) + grain * r.uniform(0, 0.35), 0.1, 1) * cover
        tint = np.array([1, r.uniform(0.93, 1), r.uniform(0.78, 1)]) if r.random() < 0.5 else 1
        ink = white * tint * r.uniform(0.9, 1.15) if r.random() < 0.92 else np.full(3, r.uniform(0, 45))
        ink = ink * (1 + grain[..., None] * r.uniform(0, 0.09))
        before = out
        if kind in ("cracks", "holes") and r.random() < 0.4:  # the raised edge throws a shadow
            move = np.float32([[1, 0, r.choice([-1, 1]) * r.uniform(0.6, 2)], [0, 1, r.choice([-1, 1]) * r.uniform(0.6, 2)]])
            shade = cv2.GaussianBlur(cv2.warpAffine(cover, move, (w, h)), (0, 0), 0.7)
            out = out * (1 - r.uniform(0.15, 0.6) * shade[..., None])
        out = out * (1 - strength[..., None]) + ink * strength[..., None]
        # Only what can be seen counts.
        total |= (cover > 0.3) & (np.abs(out - before).max(2) > 12)
    return out.clip(0, 255).astype(np.uint8), total


def aged(rgb, r):
    """The photo as an old print, still without damage."""
    out = rgb.astype(np.float32)
    if r.random() < 0.7:
        gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY).astype(np.float32)[..., None]
        out = np.repeat(gray, 3, 2)
        if r.random() < 0.65:
            out = out / 255
            out = np.stack([out[..., 0] ** r.uniform(0.6, 1), out[..., 1] ** r.uniform(0.85, 1.15), out[..., 2] ** r.uniform(1, 1.9)], 2) * 255
    low = r.uniform(0, 60)
    out = low + out * (r.uniform(175, 255) - low) / 255
    if r.random() < 0.5:
        out = cv2.GaussianBlur(out, (0, 0), r.uniform(0.4, 1.6))
    if r.random() < 0.6:
        noise = r.normal(0, r.uniform(1, 11), out.shape[:2]).astype(np.float32)
        out = out + cv2.GaussianBlur(noise, (0, 0), r.uniform(0.3, 1.1))[..., None]
    return out.clip(0, 255).astype(np.uint8)


def scanned(rgb, r):
    """What a scanner and a file format do to all of it."""
    if r.random() < 0.5:
        rgb = cv2.GaussianBlur(rgb, (0, 0), r.uniform(0.3, 1))
    if r.random() < 0.7:
        rgb = cv2.imdecode(cv2.imencode(".jpg", rgb[..., ::-1], [cv2.IMWRITE_JPEG_QUALITY, int(r.integers(45, 97))])[1], 1)[..., ::-1]
    return rgb


def sample(photo, r, size=256):
    """A square piece of the photo at a random scale, with damage, and its mask."""
    h, w = photo.shape[:2]
    side = min(h, w, int(size * r.uniform(0.6, 2.4)))
    y, x = r.integers(0, h - side + 1), r.integers(0, w - side + 1)
    piece = cv2.resize(photo[y:y + side, x:x + side], (size, size), interpolation=cv2.INTER_AREA if side > size else cv2.INTER_CUBIC)
    if r.random() < 0.5:
        piece = piece[:, ::-1]
    piece, mask = aged(piece, r), np.zeros((size, size), bool)
    if r.random() < 0.88:
        piece, mask = damage(piece, r)
    if r.random() < 0.12:  # the white edge of a print is not damage
        t, side = int(r.integers(4, 40)), r.integers(4)
        part = [np.s_[:t], np.s_[-t:], np.s_[:, :t], np.s_[:, -t:]][side]
        piece = piece.copy()
        piece[part], mask[part] = int(r.integers(200, 256)), False
    return scanned(piece, r), mask
