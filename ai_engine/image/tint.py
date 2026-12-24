"""Changes the colour of areas the user painted. Light and shade stay as they are. Not AI."""
import cv2
import numpy as np
from PIL import Image

from ..core.errors import JobError
from ..core.imaging import load_image, save_result

STRIP = 512


def _soft_mask(mask, light, radius):
    """Guided filter: moves the edge of the painted area to the nearest edge in the photo."""
    k = (2 * radius + 1, 2 * radius + 1)
    m, g = mask.astype(np.float32), light.astype(np.float32) / 255
    mg, mm = cv2.blur(g, k), cv2.blur(m, k)
    a = (cv2.blur(g * m, k) - mg * mm) / (cv2.blur(g * g, k) - mg * mg + 4e-4)
    b = mm - a * mg
    out = (cv2.blur(a, k) * g + cv2.blur(b, k)).clip(0, 1)
    out[cv2.dilate(mask, np.ones(k, np.uint8)) == 0] = 0
    return out


def _index(shape, strokes, colors, scale=1.0):
    """For each pixel 0, or the number of its colour. Strokes paint in order, so a later colour or eraser wins."""
    index = np.zeros(shape, np.uint8)
    for s in strokes:
        pts = np.round(np.array(s["points"], np.float64).reshape(-1, 2) * scale).astype(np.int32)
        value, width = 0 if s["erase"] else colors.index(s["color"]) + 1, max(1, round(s["width"] * scale))
        if len(pts) > 1:
            cv2.polylines(index, [pts.reshape(-1, 1, 2)], False, value, width)
        for x, y in (pts[0], pts[-1]):
            cv2.circle(index, (int(x), int(y)), width // 2, value, -1)
    return index


def suggest(rgb, stroke, scale=1.0, ab=None):
    """How light the painted place is (0 to 100), and a colour for it: the estimate of the AI (ab) or the colour that is there."""
    area = _index(rgb.shape[:2], [{**stroke, "erase": False}], [stroke["color"]], scale) > 0
    if not area.any():
        raise JobError("This place is outside the photo.", "INVALID_INPUT")
    ys, xs = np.nonzero(area)
    lab = cv2.cvtColor(rgb[ys, xs][None].astype(np.float32) / 255, cv2.COLOR_RGB2LAB)[0]
    light = float(np.median(lab[:, 0]))
    if ab is None:
        a, b = np.median(lab[:, 1:], 0)
    else:
        h, w = rgb.shape[:2]
        a, b = np.median(ab[ys * ab.shape[0] // h, xs * ab.shape[1] // w], 0)
    if np.hypot(a, b) < 5:
        return light, None
    color = cv2.cvtColor(np.float32([[[min(max(light, 25), 85), a, b]]]), cv2.COLOR_LAB2RGB)[0, 0]
    return light, "#%02x%02x%02x" % tuple(int(round(v * 255)) for v in color.clip(0, 1))


def tint(rgb, strokes, strength, progress=lambda done, total: None, check=lambda: None, scale=1.0):
    """scale: size of rgb relative to the original, for previews of a reduced photo."""
    h, w = rgb.shape[:2]
    colors = sorted({s["color"] for s in strokes if not s["erase"]})
    index = _index((h, w), strokes, colors, scale)
    if not index.any():
        raise JobError("No area is painted. Choose a color and paint over the area to change.", "NOTHING_TO_DO")
    out, light = rgb.copy(), cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)
    radius = max(2, round(max(h, w) / 250))
    for i, color in enumerate(colors):
        area = (index == i + 1).astype(np.uint8)
        if area.any():
            target = np.float32([[[int(color[j:j + 2], 16) / 255 for j in (1, 3, 5)]]])
            tl, ta, tb = cv2.cvtColor(target, cv2.COLOR_RGB2LAB)[0, 0]
            soft = _soft_mask(area, light, radius) * strength
            ys = np.nonzero(soft.any(axis=1))[0]
            for y in range(ys.min(), ys.max() + 1, STRIP):
                part, m = out[y:y + STRIP], soft[y:y + STRIP]
                lab = cv2.cvtColor(part.astype(np.float32) / 255, cv2.COLOR_RGB2LAB)
                # Deep shadows and bright highlights hold little colour in reality.
                lum = lab[..., 0]
                room = np.minimum(np.minimum(lum / max(tl, 1), (100 - lum) / max(100 - tl, 1)), 1)
                lab[..., 1] += (ta * room - lab[..., 1]) * m
                lab[..., 2] += (tb * room - lab[..., 2]) * m
                new = (cv2.cvtColor(lab, cv2.COLOR_LAB2RGB).clip(0, 1) * 255).round().astype(np.uint8)
                part[m > 0] = new[m > 0]
                check()
        progress(i + 1, len(colors))
    return out


def run(session, job, progress, check):
    p = job["params"]
    out = tint(load_image(job["source"]), p["strokes"], p["strength"], progress, check)
    return save_result(Image.fromarray(out), job["out_dir"], job["source"], "recolored", f"job-{job['id']}",
                       "Colours of some areas were chosen by hand in RestoreAI Studio.")


def ram_bytes(width, height):
    return width * height * 50 + 200 * 1024**2
