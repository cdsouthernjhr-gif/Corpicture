"""Reading and writing photos. Source files are only ever read."""
import os
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps, PngImagePlugin


class JobError(Exception):
    """A problem the user can understand and act on."""


def load_image(path):
    try:
        with Image.open(path) as im:
            return np.asarray(ImageOps.exif_transpose(im).convert("RGB"))
    except (OSError, Image.DecompressionBombError) as e:
        raise JobError(f"Cannot read this image: {e}") from e


def free_name(folder, stem, suffix):
    n = 1
    while True:
        path = Path(folder) / (f"{stem}{suffix}" if n == 1 else f"{stem} ({n}){suffix}")
        if not path.exists():
            return path
        n += 1


def save_result(image, out_dir, source, tag, unique, note):
    """Write a PNG under a new name; existing files are never replaced."""
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    info = PngImagePlugin.PngInfo()
    info.add_text("Software", "RestoreAI Studio")
    info.add_text("Comment", note)
    # Write to a side file first, so a crash never leaves a half-written result.
    part = out_dir / f".{unique}.part"
    image.save(part, "PNG", compress_level=3, pnginfo=info)
    while True:
        final = free_name(out_dir, f"{Path(source).stem}_{tag}", ".png")
        try:
            os.close(os.open(final, os.O_CREAT | os.O_EXCL))  # claim the name
            break
        except FileExistsError:
            continue
    os.replace(part, final)
    return final
