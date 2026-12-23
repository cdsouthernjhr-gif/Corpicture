"""Manual corrections: crop, turn, light, colour, noise and sharpness. Not AI."""
import cv2
import numpy as np
from PIL import Image

from ..core.errors import JobError
from ..core.imaging import load_image, save_result

STRIP = 512
OVERLAP = 24  # rows shared by strips, so that filters leave no seams


def _curves(rgb, p):
    """One lookup table per channel for exposure, white balance, brightness and contrast."""
    x = np.arange(256, dtype=np.float64) / 255
    linear = np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)
    gains = np.ones(3)
    if p["auto_white_balance"]:
        step = max(1, max(rgb.shape[:2]) // 800)
        small = rgb[::step, ::step].reshape(-1, 3)
        # "Shades of gray": between the average color and the brightest color of the photo.
        level = (linear[small] ** 6).mean(0) ** (1 / 6)
        gains = np.clip(level.mean() / np.maximum(level, 1e-4), 0.5, 2)
    t, g = p["temperature"], p["tint"]
    gains = gains * np.array([1 + 0.3 * t, 1 - 0.2 * g, 1 - 0.3 * t])
    out = []
    for gain in gains:
        y = np.clip(linear * gain * 2 ** p["exposure"], 0, 1)
        y = np.where(y <= 0.0031308, y * 12.92, 1.055 * y ** (1 / 2.4) - 0.055)
        y = (y - 0.5) * (1 + p["contrast"] * 0.6) + 0.5 + p["brightness"] * 0.25
        out.append((y.clip(0, 1) * 255).round())
    return np.stack(out, 1).astype(np.uint8)[None]


def edit(rgb, p, scale=1.0, progress=lambda done, total: None, check=lambda: None):
    """scale: size of rgb relative to the original, for previews of a reduced photo."""
    rgb = np.rot90(rgb, -(p["rotate"] // 90) % 4)  # clockwise
    if p["crop"]:  # in pixels of the turned photo
        x, y, w, h = (round(v * scale) for v in p["crop"])
        H, W = rgb.shape[:2]
        x, y = min(max(x, 0), W - 1), min(max(y, 0), H - 1)
        rgb = rgb[y:min(H, y + max(1, h)), x:min(W, x + max(1, w))]
        if min(rgb.shape[:2]) < 1:
            raise JobError("The crop is outside the photo.", "INVALID_INPUT")
    rgb = np.ascontiguousarray(rgb)
    lut = _curves(rgb, p)
    h = rgb.shape[0]
    out = np.empty_like(rgb)
    sigma = max(0.6, 1.2 * scale)
    for y in range(0, h, STRIP):
        a, b = max(0, y - OVERLAP), min(h, y + STRIP + OVERLAP)
        part = rgb[a:b]
        if p["denoise"]:
            part = cv2.fastNlMeansDenoisingColored(part, None, 9 * p["denoise"] * max(scale, 0.4), 12 * p["denoise"], 5, 13)
        part = cv2.LUT(part, lut)
        if p["saturation"]:
            gray = cv2.cvtColor(cv2.cvtColor(part, cv2.COLOR_RGB2GRAY), cv2.COLOR_GRAY2RGB)
            k = 1 + p["saturation"]
            part = cv2.addWeighted(part, k, gray, 1 - k, 0)
        if p["sharpness"]:
            blur = cv2.GaussianBlur(part, (0, 0), sigma)
            part = cv2.addWeighted(part, 1 + 1.5 * p["sharpness"], blur, -1.5 * p["sharpness"], 0)
        end = min(h, y + STRIP)
        out[y:end] = part[y - a:end - a]
        check()
        progress(end, h)
    return out


def preview(path, p, longest=1400):
    rgb = load_image(path)
    scale = min(1.0, longest / max(rgb.shape[:2]))
    if scale < 1:
        rgb = cv2.resize(rgb, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA)
    return edit(rgb, p, scale)


def run(session, job, progress, check):
    out = edit(load_image(job["source"]), job["params"], 1.0, progress, check)
    return save_result(Image.fromarray(out), job["out_dir"], job["source"], "edited", f"job-{job['id']}",
                       "Edited by hand in RestoreAI Studio.")


def ram_bytes(width, height):
    return width * height * 12 + 300 * 1024**2
