"""Runs one AI job in its own process, so a crash cannot take the app down and all
model memory is returned to Windows when the job ends.

Reads the job as one JSON line on stdin and writes JSON lines to stdout. When stdin
closes, the backend is gone and the worker stops.
"""
import json
import os
import sys
import threading
import time

EXIT_PROVIDER = 3  # the GPU could not run the model; the backend retries on the CPU


def send(**message):
    print(json.dumps(message), flush=True)


def main():
    job = json.loads(sys.stdin.readline())

    def watch_parent():
        sys.stdin.read()
        os._exit(4)

    threading.Thread(target=watch_parent, daemon=True).start()

    import psutil

    from . import upscale
    from .inference_probe import DML

    proc = psutil.Process()
    try:
        if job["type"] != "photo_upscale":
            raise upscale.JobError(f"Unknown job type: {job['type']}")
        try:
            import onnxruntime as ort

            opts = ort.SessionOptions()
            opts.log_severity_level = 3
            if job["provider"] == DML:
                opts.enable_mem_pattern = False
                opts.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
            else:
                opts.intra_op_num_threads = job["threads"]
            session = ort.InferenceSession(job["model_path"], opts, providers=[job["provider"]])
            if job["provider"] not in session.get_providers():
                raise RuntimeError(f"{job['provider']} is not available")
        except Exception as e:
            send(error=f"Cannot start the AI model: {e}")
            return EXIT_PROVIDER

        def check():
            used = proc.memory_info().rss
            if used > job["ram_limit"]:
                raise upscale.JobError(f"Stopped: memory use reached {used / 1024**3:.1f} GB, above the limit in Settings.")

        start = time.perf_counter()
        first = []

        def progress(done, total):
            first.append(done) if not first else None
            seconds = time.perf_counter() - start
            rate = (done - first[0]) / seconds if seconds > 0 else 0
            send(done=done, total=total, eta=round((total - done) / rate) if rate else None)

        path = upscale.upscale(session, job["source"], job["temp"], job["out_dir"], job["scale"], job["tile"],
                               progress, check)
        mem = proc.memory_info()
        send(output=str(path), stats={"seconds": round(time.perf_counter() - start, 1),
                                      "peak_ram_mb": round(getattr(mem, "peak_wset", mem.rss) / 1e6),
                                      "tile": job["tile"]})
        return 0
    except upscale.JobError as e:
        send(error=str(e))
        return 1
    except MemoryError:
        send(error="Not enough memory. Close other programs or choose a smaller image.")
        return 1
    except Exception as e:
        # GPU drivers can also fail in the middle of a run.
        send(error=f"{type(e).__name__}: {e}")
        return EXIT_PROVIDER if job["provider"] == DML else 1


if __name__ == "__main__":
    sys.exit(main())
