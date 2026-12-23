"""Measure LaMa and DDColor on this CPU with damage and colours whose true answer is known.

    pip install onnxruntime opencv-python-headless scikit-image psutil
    python tools/benchmark_photo_models.py lama inpainting_lama_2025jan.onnx --out folder
    python tools/benchmark_photo_models.py ddcolor ddcolor-tiny-fp16.onnx --out folder

Run one model per process: peak RAM is for the whole process.
"""
import argparse
import json
import threading
import time
from pathlib import Path

import cv2
import numpy as np
import onnxruntime as ort
import psutil
from skimage import data

SIZE = 512


def psnr(a, b, mask=None):
    d = (a.astype(np.float64) - b) ** 2
    return round(float(10 * np.log10(255**2 / (d[mask] if mask is not None else d).mean())), 2)


def damage_masks():
    rng = np.random.default_rng(3)
    scratches = np.zeros((SIZE, SIZE), np.uint8)
    for _ in range(14):
        p, q = rng.integers(0, SIZE, (2, 2)).tolist()
        cv2.line(scratches, p, q, 255, int(rng.integers(2, 6)))
    hole = np.zeros((SIZE, SIZE), np.uint8)
    cv2.rectangle(hole, (330, 20), (470, 270), 255, -1)
    return {"scratches": scratches, "large_hole": hole}


def lama(run, out):
    photo = data.astronaut()
    rows = []
    for name, mask in damage_masks().items():
        m = mask > 0
        damaged = photo.copy()
        damaged[m] = 255
        x = {"image": damaged.astype(np.float32).transpose(2, 0, 1)[None] / 255,
             "mask": m.astype(np.float32)[None, None]}
        y, seconds = run(x)
        ai = damaged.copy()  # keep every undamaged pixel exactly as it was
        ai[m] = y[0].transpose(1, 2, 0).clip(0, 255).round().astype(np.uint8)[m]
        classic = cv2.inpaint(damaged, mask, 5, cv2.INPAINT_TELEA)
        rows.append({"case": name, "seconds": seconds, "psnr_ai_in_mask": psnr(ai, photo, m),
                     "psnr_opencv_in_mask": psnr(classic, photo, m)})
        cv2.imwrite(str(out / f"lama_{name}.png"), np.hstack([damaged, classic, ai, photo])[..., ::-1])
    return rows


def ddcolor(run, out):
    rows = []
    for name in ("astronaut", "coffee", "chelsea", "rocket"):
        photo = getattr(data, name)()
        h, w = photo.shape[:2]
        gray = cv2.cvtColor(photo, cv2.COLOR_RGB2GRAY)
        rgb = np.repeat(gray[..., None], 3, 2).astype(np.float32) / 255
        light = cv2.cvtColor(rgb, cv2.COLOR_RGB2LAB)[..., :1]
        small = cv2.resize(rgb, (SIZE, SIZE), interpolation=cv2.INTER_AREA)
        y, seconds = run({"input": small.transpose(2, 0, 1)[None]})
        ab = cv2.resize(y[0].transpose(1, 2, 0), (w, h))
        colour = cv2.cvtColor(np.dstack([light, ab]).astype(np.float32), cv2.COLOR_LAB2RGB)
        colour = (colour.clip(0, 1) * 255).round().astype(np.uint8)
        true_ab = cv2.cvtColor(photo.astype(np.float32) / 255, cv2.COLOR_RGB2LAB)[..., 1:]
        rows.append({"case": name, "seconds": seconds,
                     "colour_error_ai": round(float(np.linalg.norm(ab - true_ab, axis=2).mean()), 1),
                     "colour_error_gray": round(float(np.linalg.norm(true_ab, axis=2).mean()), 1),
                     "saturation_ai": round(float(np.linalg.norm(ab, axis=2).mean()), 1)})
        view = np.hstack([np.repeat(gray[..., None], 3, 2), colour, photo])
        cv2.imwrite(str(out / f"ddcolor_{name}.png"), view[..., ::-1])
    return rows


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("kind", choices=["lama", "ddcolor"])
    ap.add_argument("model")
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--threads", type=int, default=psutil.cpu_count(logical=False) or 1)
    ap.add_argument("--default-memory", action="store_true", help="use ONNX Runtime's default memory settings")
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)

    proc, peak = psutil.Process(), [0]

    def watch():
        while True:
            peak[0] = max(peak[0], proc.memory_info().rss)
            time.sleep(0.005)

    threading.Thread(target=watch, daemon=True).start()
    opts = ort.SessionOptions()
    opts.log_severity_level = 3
    opts.intra_op_num_threads = a.threads
    # DDColor peaks at 3.4 GB with ONNX Runtime's defaults and 1.5 GB with these.
    # LaMa does the opposite (0.9 GB default, 1.3 GB with these), so it keeps the defaults.
    if a.kind == "ddcolor" and not a.default_memory:
        opts.enable_cpu_mem_arena = False
        opts.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_EXTENDED
    start = time.perf_counter()
    session = ort.InferenceSession(a.model, opts, providers=["CPUExecutionProvider"])
    load = round(time.perf_counter() - start, 2)

    def run(x):
        t = time.perf_counter()
        y = session.run(None, x)[0]
        return y, round(time.perf_counter() - t, 2)

    rows = {"lama": lama, "ddcolor": ddcolor}[a.kind](run, a.out)
    print(json.dumps({"model": Path(a.model).name, "threads": a.threads, "load_seconds": load,
                      "peak_ram_mb": round(peak[0] / 1e6), "cases": rows}, indent=1))


if __name__ == "__main__":
    main()
