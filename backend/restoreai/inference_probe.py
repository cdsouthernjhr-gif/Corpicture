"""Test which ONNX Runtime providers really work on this PC, using a real AI model.

Each provider runs in its own process: a crash or hang in a GPU driver is reported as a
failed provider and the CPU is used instead.
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MODEL = ROOT / "models" / "bundled" / "realesr-general-x4v3.onnx"
CPU, DML = "CPUExecutionProvider", "DmlExecutionProvider"
TILES = (128, 256)
MAX_DIFF = 0.02  # largest accepted pixel difference from the CPU result, on a 0..1 scale


def run_provider(provider, model, ref_dir):
    """Runs inside the child process."""
    import numpy as np
    import onnxruntime as ort
    import psutil

    if provider not in ort.get_available_providers():
        return {"provider": provider, "ok": False, "error": "not available in this ONNX Runtime"}
    opts = ort.SessionOptions()
    opts.log_severity_level = 3
    if provider == DML:  # required by the DirectML provider
        opts.enable_mem_pattern = False
        opts.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
    else:
        opts.intra_op_num_threads = psutil.cpu_count(logical=False) or 1
    session = ort.InferenceSession(str(model), opts, providers=[provider])
    if provider not in session.get_providers():
        return {"provider": provider, "ok": False, "error": "ONNX Runtime fell back to CPU"}

    result = {"provider": provider, "ok": True, "tiles": []}
    for tile in TILES:
        x = np.random.default_rng(tile).random((1, 3, tile, tile), dtype=np.float32)
        session.run(None, {"input": x})  # warm-up
        start = time.perf_counter()
        y = session.run(None, {"input": x})[0]
        entry = {"tile": tile, "seconds": round(time.perf_counter() - start, 3)}
        if y.shape != (1, 3, tile * 4, tile * 4) or not np.isfinite(y).all():
            return {**result, "ok": False, "error": f"invalid output for tile {tile}"}
        ref = Path(ref_dir) / f"{tile}.npy"
        if provider == CPU:
            np.save(ref, y)
        elif ref.exists():
            entry["max_diff"] = round(float(np.abs(np.load(ref) - y).max()), 5)
            if entry["max_diff"] > MAX_DIFF:
                return {**result, "ok": False, "error": f"output differs from CPU by {entry['max_diff']}"}
        result["tiles"].append(entry)
    mem = psutil.Process().memory_info()
    result["peak_ram_mb"] = round(getattr(mem, "peak_wset", mem.rss) / 1e6)
    return result


def probe(provider, model, ref_dir, timeout=180):
    cmd = [sys.executable, os.path.abspath(__file__), "--child", provider,
           "--model", str(model), "--ref", str(ref_dir)]
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout,
                           stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return {"provider": provider, "ok": False, "error": f"no answer after {timeout} s"}
    try:
        return json.loads(p.stdout.strip().splitlines()[-1])
    except (IndexError, ValueError):
        tail = (p.stderr.strip().splitlines() or ["no message"])[-1]
        return {"provider": provider, "ok": False, "error": f"process ended with code {p.returncode}: {tail}"}


def choose(results):
    """The GPU is used only if it works and is faster than the CPU at the largest tile."""
    ok = {r["provider"]: r["tiles"][-1]["seconds"] for r in results if r["ok"]}
    if CPU not in ok:
        return None
    return DML if DML in ok and ok[DML] < ok[CPU] else CPU


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out")
    ap.add_argument("--model", default=str(MODEL))
    ap.add_argument("--child")
    ap.add_argument("--ref")
    a = ap.parse_args()
    if a.child:
        print(json.dumps(run_provider(a.child, a.model, a.ref)))
        return 0
    with tempfile.TemporaryDirectory() as ref:
        results = [probe(p, a.model, ref) for p in (CPU, DML)]
    report = {"schema": 1, "model": Path(a.model).name, "results": results, "selected": choose(results)}
    text = json.dumps(report, indent=2)
    print(text)
    if a.out:
        Path(a.out).parent.mkdir(parents=True, exist_ok=True)
        Path(a.out).write_text(text, encoding="utf-8")
    if report["selected"] is None:
        print("CPU inference failed: the local AI features cannot run on this PC.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
