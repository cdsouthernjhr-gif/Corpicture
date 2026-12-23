"""Draws the app icon: a photo that is old on the left and restored on the right.  python scripts/make_icons.py"""
from pathlib import Path

from PIL import Image, ImageDraw

ROOT, N = Path(__file__).parents[1], 1024


def scene(sky, sun, far, near):
    im = Image.new("RGB", (N, N), sky)
    d = ImageDraw.Draw(im)
    d.ellipse((600, 270, 740, 410), fill=sun)
    d.polygon([(190, 800), (430, 400), (670, 800)], fill=far)
    d.polygon([(420, 800), (650, 520), (900, 800)], fill=near)
    return im


old = scene("#8f8878", "#c9c1ac", "#6d6658", "#575146")
ImageDraw.Draw(old).line([(230, 240), (330, 420), (290, 560), (400, 800)], fill="#e8e2d2", width=16, joint="curve")
new = scene("#4aa8ff", "#ffd45c", "#2e7d5b", "#1f5c8f")
half = Image.new("L", (N, N), 0)
ImageDraw.Draw(half).rectangle((N // 2, 0, N, N), fill=255)
picture = Image.composite(new, old, half)
ImageDraw.Draw(picture).rectangle((N // 2 - 9, 0, N // 2 + 9, N), fill="white")
frame = Image.new("L", (N, N), 0)
ImageDraw.Draw(frame).rounded_rectangle((190, 210, 834, 814), 50, fill=255)
back = Image.new("RGB", (N, N), "#1b2230")
back.paste(picture, mask=frame)
outline = Image.new("L", (N, N), 0)
ImageDraw.Draw(outline).rounded_rectangle((40, 40, N - 40, N - 40), 210, fill=255)
icon = back.convert("RGBA")
icon.putalpha(outline)

icon.save(ROOT / "apps/windows/windows/runner/resources/app_icon.ico", sizes=[(s, s) for s in (16, 24, 32, 48, 64, 128, 256)])
for name, size in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
    icon.resize((size, size), Image.LANCZOS).save(ROOT / f"apps/android/android/app/src/main/res/mipmap-{name}/ic_launcher.png")
