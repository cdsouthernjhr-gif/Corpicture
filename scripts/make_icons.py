"""Makes the icons of all apps from assets/icon.jpg.  python scripts/make_icons.py"""
from pathlib import Path

import cv2
import numpy as np
from PIL import Image, ImageDraw

ROOT = Path(__file__).parents[1]
TILE, ROUND = (438, 121, 970, 648), 104  # the glass tile in the picture
ART = (486, 172, 926, 486)  # what is above the name
source = Image.open(ROOT / "assets/icon.jpg").convert("RGB")


def rounded(size, box, radius):
    """A soft-edged mask."""
    mask = Image.new("L", (size[0] * 4, size[1] * 4), 0)
    ImageDraw.Draw(mask).rounded_rectangle([v * 4 for v in box], radius * 4, fill=255)
    return mask.resize(size, Image.LANCZOS)


# Windows: the tile with transparent corners. The name cannot be read below 48 pixels, so small icons show only the art.
tile = source.crop(TILE)
w, h = tile.size
tile.putalpha(rounded((w, h), (1, 1, w - 2, h - 2), ROUND))
large = tile.resize((256, 256), Image.LANCZOS)
x, y, side = (ART[0] + ART[2]) // 2, (ART[1] + ART[3]) // 2, ART[2] - ART[0]
plain = np.asarray(source).copy()
plain[498:] = cv2.GaussianBlur(plain[494:498].mean(0, keepdims=True).astype(np.uint8), (0, 0), 20)  # no cut letters
small = Image.fromarray(plain).crop((x - side // 2, y - side // 2, x + side // 2, y + side // 2))
small.putalpha(rounded(small.size, (0, 0, side - 1, side - 1), 70))
pictures = [(small if s < 48 else large).resize((s, s), Image.LANCZOS) for s in (16, 24, 32, 48, 64, 128, 256)]
pictures[-1].save(ROOT / "apps/windows/windows/runner/resources/app_icon.ico", append_images=pictures[:-1], sizes=[p.size for p in pictures])

# Android cuts its own shape, so the inside of the tile goes on past its edge.
picture = np.asarray(source).copy()
inside = np.asarray(rounded(source.size, (TILE[0] + 16, TILE[1] + 16, TILE[2] - 17, TILE[3] - 17), ROUND - 16)) > 250
_, nearest = cv2.distanceTransformWithLabels((~inside).astype(np.uint8), cv2.DIST_L2, 5, labelType=cv2.DIST_LABEL_PIXEL)
colours = np.zeros((nearest.max() + 1, 3), np.uint8)
colours[nearest[inside]] = picture[inside]
filled = np.pad(colours[nearest], ((60, 60), (0, 0), (0, 0)), "edge")
soft = np.pad(inside.astype(np.float32), ((60, 60), (0, 0)))
soft = np.clip(cv2.GaussianBlur(soft, (0, 0), 6) * 2 - 1, 0, 1)[..., None]
filled = (filled * soft + cv2.GaussianBlur(filled, (0, 0), 22) * (1 - soft)).astype(np.uint8)
side, x, y = 836, 704, 385 + 60
layer = Image.fromarray(filled[y - side // 2:y + side // 2, x - side // 2:x + side // 2])
res = ROOT / "apps/android/android/app/src/main/res"
for name, k in {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}.items():
    large.resize((round(48 * k),) * 2, Image.LANCZOS).save(res / f"mipmap-{name}/ic_launcher.png")
    layer.resize((round(108 * k),) * 2, Image.LANCZOS).save(res / f"mipmap-{name}/ic_launcher_art.png")
