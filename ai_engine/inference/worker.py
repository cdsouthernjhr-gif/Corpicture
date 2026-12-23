"""Runs one AI job in its own process, so a crash cannot take the app down and all
model memory is returned to Windows when the job ends.

Reads the job as one JSON line on stdin and writes JSON lines to stdout. It stops when
the backend is gone.
"""
import json
import os
import sys
import time
import traceback

from .probe import CPU, DML
from .tasks import MODELS, TASKS

EXIT_PROVIDER = 3  # the GPU could not run the model; the backend retries on the CPU


def send(**message):
    print(json.dumps(message), flush=True)


def peak_ram_mb(proc):
    """The most memory this process ever used, not what it uses now."""
    mem = proc.memory_info()
    if hasattr(mem, "peak_wset"):
        return round(mem.peak_wset / 1e6)
    import resource
    return round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss * 1024 / 1e6)  # Linux counts in KiB


def open_session(job, name):
    import onnxruntime as ort

    opts = ort.SessionOptions()
    opts.log_severity_level = 3
    options = MODELS[name]
    provider = job["provider"] if options.gpu else CPU
    if provider == DML:
        opts.enable_mem_pattern = False
        opts.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
    else:
        opts.intra_op_num_threads = job["threads"]
    if options.low_memory:
        opts.enable_cpu_mem_arena = False
        opts.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_EXTENDED
    session = ort.InferenceSession(job["models"][name], opts, providers=[provider])
    if provider not in session.get_providers():
        raise RuntimeError(f"{provider} is not available")
    return session


def main():
    job = json.loads(sys.stdin.readline())

    import psutil

    from ..core import parent
    from ..core.errors import JobError

    parent.watch(job["parent_pid"], lambda: os._exit(4))
    proc = psutil.Process()
    try:
        task = TASKS[job["type"]]
        try:
            sessions = {name: open_session(job, name) for name in job["models"]}
        except Exception as e:
            send(error=f"Cannot start the AI model: {e}", code="MODEL_FAILED")
            return EXIT_PROVIDER
        session = sessions if task.timed else next(iter(sessions.values()), None)

        def check():
            used = proc.memory_info().rss
            if used > job["ram_limit"]:
                raise JobError(f"Stopped: memory use reached {used / 1024**3:.1f} GB, above the limit in Settings.", "INSUFFICIENT_RAM")

        start = time.perf_counter()
        first = []

        def progress(done, total):
            first.append(done) if not first else None
            seconds = time.perf_counter() - start
            rate = (done - first[0]) / seconds if seconds > 0 else 0
            send(done=done, total=total, eta=round((total - done) / rate) if rate else None)

        path = task.run(session, job, progress, check)
        send(output=str(path), stats={"seconds": round(time.perf_counter() - start, 1),
                                      "peak_ram_mb": peak_ram_mb(proc),
                                      "tile": job["tile"]})
        return 0
    except JobError as e:
        send(error=str(e), code=e.code)
        return 1
    except MemoryError:
        send(error="Not enough memory. Close other programs or choose a smaller image.", code="INSUFFICIENT_RAM")
        return 1
    except Exception as e:
        # GPU drivers can also fail in the middle of a run.
        traceback.print_exc()  # goes to the log file
        send(error=f"{type(e).__name__}: {e}", code="GPU_FAILED" if job["provider"] == DML else "PROCESSING_FAILED")
        return EXIT_PROVIDER if job["provider"] == DML else 1


if __name__ == "__main__":
    sys.exit(main())
