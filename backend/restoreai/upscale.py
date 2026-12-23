"""Tiled Real-ESRGAN upscaling that can stop and continue after any tile."""
import json
import math
import os
import time
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

NET_SCALE = 4
PAD = 16  # context around each tile, so tile borders do not show


class JobError(Exception):
    """A problem the user can understand and act on."""


def output_size(width, height, scale):
    return width * scale, height * scale


def temp_bytes(width, height):
    return width * height * 3 * NET_SCALE**2


def ram_bytes(width, height):
    """Decoded input plus the full result while it is encoded as PNG."""
    return width * height * 3 * (1 + 2 * NET_SCALE**2) + 600 * 1024**2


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


def upscale(session, source, folder, out_dir, scale, tile, progress, check=lambda: None):
    """Returns the path of the new PNG. The source file is only ever read."""
    source, folder = Path(source), Path(folder)
    img = load_image(source)
    h, w = img.shape[:2]
    core = tile - 2 * PAD
    cols, rows = math.ceil(w / core), math.ceil(h / core)
    total = cols * rows

    # Finished tiles stay in raw.bin; state.json says how many and for which input.
    st = source.stat()
    key = [str(source), st.st_size, st.st_mtime_ns, w, h, tile]
    raw, state = folder / "raw.bin", folder / "state.json"
    done = 0
    try:
        saved = json.loads(state.read_text())
        if saved["key"] == key and raw.stat().st_size == temp_bytes(w, h):
            done = saved["done"]
    except (OSError, ValueError, KeyError):
        pass  # nothing usable to continue from
    shape = (h * NET_SCALE, w * NET_SCALE, 3)
    out = np.memmap(raw, np.uint8, "r+" if done else "w+", shape=shape)
    padded = np.pad(img, ((PAD, PAD + core), (PAD, PAD + core), (0, 0)), "symmetric" if min(h, w) >= core + PAD else "edge")

    def save_state(n):
        out.flush()
        tmp = state.with_suffix(".tmp")
        tmp.write_text(json.dumps({"key": key, "done": n}))
        os.replace(tmp, state)

    last_save = time.monotonic()
    progress(done, total)
    for i in range(done, total):
        r, c = divmod(i, cols)
        y, x = r * core, c * core
        block = padded[y:y + tile, x:x + tile].astype(np.float32).transpose(2, 0, 1)[None] / 255
        res = session.run(None, {"input": block})[0][0]
        res = (res.clip(0, 1) * 255).round().astype(np.uint8).transpose(1, 2, 0)
        ch, cw = min(core, h - y), min(core, w - x)
        s, p = NET_SCALE, PAD * NET_SCALE
        out[y * s:(y + ch) * s, x * s:(x + cw) * s] = res[p:p + ch * s, p:p + cw * s]
        check()
        if time.monotonic() - last_save > 5 or i + 1 == total:
            save_state(i + 1)
            last_save = time.monotonic()
        progress(i + 1, total)

    result = Image.fromarray(np.asarray(out))
    if scale != NET_SCALE:
        result = result.resize(output_size(w, h, scale), Image.LANCZOS)
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    # Write to a side file first, so a crash never leaves a half-written result.
    part = out_dir / f".{folder.name}.part"
    result.save(part, "PNG", compress_level=3)
    del result
    out._mmap.close()  # Windows cannot delete a file that is still mapped
    while True:
        final = free_name(out_dir, f"{source.stem}_x{scale}", ".png")
        try:
            os.close(os.open(final, os.O_CREAT | os.O_EXCL))  # claim the name; never overwrite
            break
        except FileExistsError:
            continue
    os.replace(part, final)
    return final
