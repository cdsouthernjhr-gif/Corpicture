"""Find and repair scratches, dust, tears and holes (LaMa inpainting)."""
import cv2
import numpy as np
from PIL import Image

from ..core.errors import JobError
from ..core.imaging import load_image, save_result

NET = 512
CORE = 256  # middle part of each window that is used; the rest is context
MAX_RADIUS = 64  # holes with a larger half-width are repaired at a lower resolution


def find_damage(rgb, sensitivity=0.5):
    """Suggest a mask of long, thin, light scratches. Classic image processing, not AI: it misses
    dark or faint damage and can mistake real bright lines for scratches, so the user must check it."""
    h, w = rgb.shape[:2]
    shrink = max(1.0, max(h, w) / 1200)
    gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)
    small = cv2.resize(gray, (round(w / shrink), round(h / shrink)), interpolation=cv2.INTER_AREA)
    size = max(small.shape)
    width = max(7, round(size * 0.01) | 1)
    # Remove everything wider than a scratch, then everything that is not a straight line.
    thin = cv2.morphologyEx(small, cv2.MORPH_TOPHAT, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (width, width)))
    length = max(15, round(size * 0.05) | 1)
    lines = np.zeros_like(thin)
    for angle in np.arange(0, 180, 7.5):
        k = np.zeros((length, length), np.uint8)
        c, r = length // 2, np.deg2rad(angle)
        d = (round(c * np.cos(r)), round(c * np.sin(r)))
        cv2.line(k, (c - d[0], c - d[1]), (c + d[0], c + d[1]), 1)
        lines = np.maximum(lines, cv2.morphologyEx(thin, cv2.MORPH_OPEN, k))
    limit = 75 - 60 * sensitivity
    # Scratches are missing print, so they are among the lightest parts of the photo.
    light = small > np.percentile(small, 60)
    seed = ((lines > limit) & light).astype(np.uint8)
    # Grow along the line to its real edges and ends.
    near = cv2.dilate(seed, np.ones((width, width), np.uint8))
    found = ((thin > limit * 0.5) & (near > 0)).astype(np.uint8) * 255
    if not found.any():
        return np.zeros((h, w), np.uint8)
    found = cv2.dilate(found, np.ones((3, 3), np.uint8))
    return cv2.resize(found, (w, h), interpolation=cv2.INTER_NEAREST)


def build_mask(rgb, params):
    """Automatic mask plus the user's brush strokes, in the order they were drawn."""
    h, w = rgb.shape[:2]
    mask = find_damage(rgb, params["sensitivity"]) if params["auto"] else np.zeros((h, w), np.uint8)
    for s in params["strokes"]:
        pts = np.round(np.array(s["points"], np.float64).reshape(-1, 2)).astype(np.int32)
        value, width = 0 if s["erase"] else 255, max(1, round(s["width"]))
        if len(pts) > 1:
            cv2.polylines(mask, [pts.reshape(-1, 1, 2)], False, value, width)
        for x, y in (pts[0], pts[-1]):
            cv2.circle(mask, (int(x), int(y)), width // 2, value, -1)
    return mask


def _window(size, start, core, full):
    """Start of a window of `full` pixels around a core, kept inside the picture where possible."""
    return int(np.clip(start - (full - core) // 2, 0, max(0, size - full)))


def inpaint(session, rgb, mask, progress=lambda done, total: None, check=lambda: None):
    """Fill mask > 0. Every other pixel stays exactly as it was."""
    out, left = rgb.copy(), mask > 0
    h, w = left.shape
    n, labels, stats, _ = cv2.connectedComponentsWithStats(left.astype(np.uint8), connectivity=8)
    radius = cv2.distanceTransform(cv2.copyMakeBorder(left.astype(np.uint8), 1, 1, 1, 1, cv2.BORDER_CONSTANT),
                                   cv2.DIST_L2, 3)[1:-1, 1:-1]
    # Group small and thin damage in one pass at full resolution; each large hole gets its own scale.
    top = np.zeros(n)
    np.maximum.at(top, labels.ravel(), radius.ravel())
    scales = np.maximum(1.0, top / MAX_RADIUS)
    scales[0] = 0
    big = [i for i in range(1, n) if scales[i] > 1]
    groups = [(scales[i], labels == i) for i in sorted(big, key=lambda i: -scales[i])]
    thin = np.isin(labels, [i for i in range(1, n) if scales[i] == 1])
    if thin.any():
        groups.append((1.0, thin))

    jobs = []
    for f, area in groups:
        core = round(CORE * f)
        ys, xs = np.nonzero(area)
        for y in range(ys.min(), ys.max() + 1, core):
            for x in range(xs.min(), xs.max() + 1, core):
                if area[y:y + core, x:x + core].any():
                    jobs.append((f, area, y, x, core))
    progress(0, len(jobs))
    for i, (f, area, y, x, core) in enumerate(jobs):
        full = round(NET * f)
        wy, wx = _window(h, y, core, full), _window(w, x, core, full)
        img, hole = out[wy:wy + full, wx:wx + full], left[wy:wy + full, wx:wx + full]
        ih, iw = hole.shape
        if (ih, iw) != (full, full):  # the photo is smaller than the window
            pad = ((0, full - ih), (0, full - iw))
            img, hole = np.pad(img, (*pad, (0, 0)), "symmetric"), np.pad(hole, pad, "symmetric")
        if full != NET:
            img = cv2.resize(img, (NET, NET), interpolation=cv2.INTER_AREA)
            hole = cv2.resize(hole.astype(np.uint8), (NET, NET), interpolation=cv2.INTER_NEAREST) > 0
            hole = cv2.dilate(hole.astype(np.uint8), np.ones((3, 3), np.uint8)) > 0
        x_in = {"image": img.astype(np.float32).transpose(2, 0, 1)[None] / 255,
                "mask": hole.astype(np.float32)[None, None]}
        res = session.run(None, x_in)[0][0].transpose(1, 2, 0).clip(0, 255)
        if full != NET:
            res = cv2.resize(res, (full, full), interpolation=cv2.INTER_CUBIC).clip(0, 255)
        part = area[y:y + core, x:x + core] & left[y:y + core, x:x + core]
        ph, pw = part.shape
        filled = res[y - wy:y - wy + ph, x - wx:x - wx + pw]
        out[y:y + ph, x:x + pw][part] = filled.round().astype(np.uint8)[part]
        left[y:y + ph, x:x + pw][part] = False  # later windows can build on this repair
        check()
        progress(i + 1, len(jobs))
    return out


def run(session, job, progress, check):
    rgb = load_image(job["source"])
    mask = build_mask(rgb, job["params"])
    if not mask.any():
        raise JobError("No damage is marked. Paint over the damaged areas, or turn on automatic detection.", "NOTHING_TO_DO")
    if (mask > 0).mean() > 0.6:
        raise JobError("More than 60% of the photo is marked. The AI needs enough intact photo to work from.", "INVALID_INPUT")
    out = inpaint(session, rgb, mask, progress, check)
    return save_result(Image.fromarray(out), job["out_dir"], job["source"], "repaired", f"job-{job['id']}",
                       "Marked areas were filled in by AI (LaMa) and are not original detail.")


def ram_bytes(width, height):
    return width * height * 30 + 1000 * 1024**2
