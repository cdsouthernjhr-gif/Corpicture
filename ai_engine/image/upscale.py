"""Tiled Real-ESRGAN upscaling that can stop and continue after any tile."""
import json
import math
import os
import time
from pathlib import Path

import numpy as np
from PIL import Image

from ..core.errors import JobError
from ..core.imaging import load_image, save_result

NET_SCALE = 4
MB = 1024**2
PAD = 16  # context around each tile, so tile borders do not show


def output_size(width, height, params):
    """Whole-number scale, or a target box. With keep_aspect the photo fits inside the box."""
    w, h = params.get("width"), params.get("height")
    if not (w or h):
        return width * params["scale"], height * params["scale"]
    fx, fy = (w or 10**9) / width, (h or 10**9) / height
    if params.get("keep_aspect", True) or not (w and h):
        fx = fy = min(fx, fy)
    if max(fx, fy) > NET_SCALE:
        raise JobError(f"This size is more than {NET_SCALE}x the photo. The largest is "
                       f"{width * NET_SCALE} × {height * NET_SCALE}.", "INVALID_INPUT")
    return max(1, round(width * fx)), max(1, round(height * fy))


def temp_bytes(width, height):
    return width * height * 3 * NET_SCALE**2


def ram_bytes(width, height):
    """Decoded input plus the full result while it is encoded as PNG."""
    return width * height * 3 * (1 + 2 * NET_SCALE**2) + 600 * MB


def upscale(session, source, folder, out_dir, params, tile, progress, check=lambda: None):
    """Returns the path of the new PNG. The source file is only ever read."""
    source, folder = Path(source), Path(folder)
    img = load_image(source)
    output_size(img.shape[1], img.shape[0], params)  # refuse an impossible size before the long work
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
    size = output_size(w, h, params)
    if size != result.size:
        result = result.resize(size, Image.LANCZOS)
    if params.get("width") or params.get("height"):
        tag, what = f"{size[0]}x{size[1]}", "resized"
    else:
        tag, what = (f"x{params['scale']}", "enlarged") if params["scale"] > 1 else ("clean", "cleaned")
    final = save_result(result, out_dir, source, tag, folder.name,
                        f"Photo {what} by AI (Real-ESRGAN). Fine detail may differ from the original.")
    del result
    out._mmap.close()  # Windows cannot delete a file that is still mapped
    return final


def run(session, job, progress, check):
    return upscale(session, job["source"], job["temp"], job["out_dir"], job["params"], job["tile"],
                   progress, check)
