"""Draws cracks on an undamaged photo, so a test knows where they are. Not the program the network learned from."""
import cv2
import numpy as np


def crack(rgb, seed, count=5):
    """Light cracks that bend, branch and change in width. Returns the damaged photo and a bool mask."""
    r = np.random.default_rng(seed)
    h, w = rgb.shape[:2]
    k, size = 4, max(h, w)
    lines = np.zeros((h * k, w * k), np.uint8)

    def walk(x, y, angle, steps, width):
        for _ in range(steps):
            angle += r.normal(0, 0.28)
            step = size * r.uniform(0.008, 0.02)
            x2, y2 = x + step * np.cos(angle), y + step * np.sin(angle)
            width = np.clip(width + r.normal(0, 0.35), 0.8, size * 0.006 + 1)
            cv2.line(lines, (int(x * k), int(y * k)), (int(x2 * k), int(y2 * k)), 255, max(1, int(width * k)), cv2.LINE_AA)
            if r.random() < 0.09 and steps > 8:
                walk(x2, y2, angle + r.choice([-1, 1]) * r.uniform(0.5, 1.3), steps // 2, width * 0.7)
            x, y = x2, y2
            if not (0 <= x < w and 0 <= y < h):
                return

    for _ in range(count):
        walk(r.uniform(0, w), r.uniform(0, h), r.uniform(0, 6.3), int(r.integers(15, 50)), r.uniform(1, 3))
    cover = cv2.resize(lines, (w, h), interpolation=cv2.INTER_AREA).astype(np.float32) / 255
    paper = np.percentile(rgb.reshape(-1, 3), 97, 0)
    grain = cv2.GaussianBlur(r.normal(0, 1, (h, w)).astype(np.float32), (0, 0), 1.2)
    alpha = (cover * np.clip(0.8 + grain * 0.5, 0.3, 1))[..., None]
    out = rgb * (1 - alpha) + paper * (1 + grain * 0.12)[..., None] * alpha
    out = cv2.GaussianBlur(out.clip(0, 255).astype(np.uint8), (0, 0), 0.5)
    out = cv2.imdecode(cv2.imencode(".jpg", out[..., ::-1], [cv2.IMWRITE_JPEG_QUALITY, 88])[1], 1)[..., ::-1]
    return out.copy(), cover > 0.35


def score(found, truth):
    """The part of the cracks that was found, and the part of the marks that is right. A pixel or two beside is fine."""
    near_truth = cv2.dilate(truth.astype(np.uint8), np.ones((5, 5))) > 0
    near_found = cv2.dilate(found.astype(np.uint8), np.ones((3, 3))) > 0
    return (truth & near_found).sum() / truth.sum(), (found & near_truth).sum() / max(1, found.sum())
