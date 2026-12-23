"""Colour for black-and-white photos (DDColor)."""
import cv2
import numpy as np
from PIL import Image

from ..core.imaging import load_image, save_result

NET = 512
STRIP = 512  # rows converted at a time, so large photos do not fill the memory


def run(session, job, progress, check):
    p = job["params"]
    rgb = load_image(job["source"])
    h, w = rgb.shape[:2]
    progress(0, 2)
    # The model sees lightness only, so faded or sepia prints work too.
    small = cv2.resize(rgb, (NET, NET), interpolation=cv2.INTER_AREA).astype(np.float32) / 255
    light = cv2.cvtColor(small, cv2.COLOR_RGB2LAB)
    light[..., 1:] = 0
    gray = cv2.cvtColor(light, cv2.COLOR_LAB2RGB)
    ab = session.run(None, {"input": gray.transpose(2, 0, 1)[None]})[0][0].transpose(1, 2, 0)
    check()
    progress(1, 2)
    if p["saturation"]:
        # Weak colors change more than strong ones, so skin does not turn orange.
        chroma = np.hypot(ab[..., 0], ab[..., 1])[..., None]
        ab = ab * (1 + p["saturation"] * np.clip(1 - chroma / 70, 0.15, 1))
    ab = ab * p["strength"]
    ab[..., 1] += p["warmth"] * 12  # blue to yellow
    ab = cv2.resize(ab.astype(np.float32), (w, h), interpolation=cv2.INTER_LINEAR)
    out = np.empty_like(rgb)
    for y in range(0, h, STRIP):
        lab = cv2.cvtColor(rgb[y:y + STRIP].astype(np.float32) / 255, cv2.COLOR_RGB2LAB)
        lab[..., 1:] = ab[y:y + STRIP]
        out[y:y + STRIP] = (cv2.cvtColor(lab, cv2.COLOR_LAB2RGB).clip(0, 1) * 255).round()
        check()
    path = save_result(Image.fromarray(out), job["out_dir"], job["source"], "color", f"job-{job['id']}",
                       "Colours were estimated by AI (DDColor). They are not the verified original colours.")
    progress(2, 2)
    return path


def ram_bytes(width, height):
    return width * height * 24 + 1600 * 1024**2
