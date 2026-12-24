"""The processing queue: one job at a time, with cancel, resume and CPU fallback."""
import json
import logging
import os
import subprocess
import sys
import threading
from pathlib import Path

import psutil

from ai_engine.core.clock import now
from ai_engine.core.errors import JobError, explain
from ai_engine.core.imaging import load_image
from ai_engine.inference.probe import CPU, DML
from ai_engine.core.paths import ROOT
from ai_engine.audio import restore
from ai_engine.image import colorize, film, upscale
from ai_engine.inference.tasks import MODELS, TASKS, models_for
from ai_engine.video import movie

from . import forecast
from ..storage import settings as settings_mod
from ..storage.temp import GB, StorageError, TempStore

log = logging.getLogger("restoreai.jobs")
TILES = {"lite": 128, "balanced": 256}
LONG = ("strokes", "scenes", "frames", "info", "folder", "stamp", "sound_info")
UNFINISHED = ("queued", "running", "interrupted")  # these may still need their temporary files


class JobQueue:
    def __init__(self, db, hardware, models, data, notify):
        self.db, self.hardware, self.models = db, hardware, models
        self.data, self.notify = Path(data), notify
        self.colors = self.data / "colors"  # what the AI estimated for photos, see colorize.py
        self._wake = threading.Event()
        self._stop = False
        self.on_done = None  # called with the job and its result before the job is marked done
        self._lock = threading.RLock()
        self._proc = None
        self._current = None
        self._cancelled = set()
        self._paused = set()
        # Whatever was running when the app last ended can be resumed by the user.
        for job in db.all("SELECT id FROM restoration_jobs WHERE status='running' AND location<>'CLOUD'"):
            self._update(job["id"], status="interrupted", note="The app closed while this job was running.")
            db.log("interrupted", job["id"])
        self.clean_temp()
        self._thread = threading.Thread(target=self._loop, daemon=True)

    def start(self):
        self._thread.start()

    def stop(self):
        with self._lock:
            self._stop = True
            if self._proc:
                self._proc.kill()
        self._wake.set()
        if self._thread.is_alive():
            self._thread.join(10)

    # --- called by the API ---

    def store(self):
        s = settings_mod.load(self.db)
        return TempStore(s.temp_dir or self.data, int(s.temp_limit_gb * GB))

    def output_dir(self, project_id):
        return Path(settings_mod.load(self.db).output_dir or self.data / "output") / f"project-{project_id}"

    def clean_temp(self):
        marks = ",".join("?" * len(UNFINISHED))
        keep = {r["id"] for r in self.db.all(f"SELECT id FROM restoration_jobs WHERE status IN ({marks})", *UNFINISHED)}
        return self.store().clean(keep)

    def get(self, job_id, full=False):
        """Without full, long lists in the settings (brush strokes, scenes) are left out."""
        row = self.db.one("SELECT * FROM restoration_jobs WHERE id=?", job_id)
        if row:
            row["params"] = json.loads(row["params"])
            if not full:
                row["params"] = {k: v for k, v in row["params"].items() if k not in LONG}
            row["stats"] = json.loads(row["stats"]) if row["stats"] else None
            if row["location"] == "CLOUD":  # cloud/adapter does this work; empty for jobs that came with a project file
                row["cloud"] = self.db.one("SELECT provider, status, consent_at, seconds, cost, currency, deleted_at FROM cloud_jobs WHERE job_id=?", job_id)
            row["help"] = explain(row["error_code"]) if row["error"] else None
        return row

    def list(self):
        return [self.get(r["id"]) for r in self.db.all("SELECT id FROM restoration_jobs ORDER BY id DESC LIMIT 200")]

    def add(self, media, job_type, params):
        job_id = self.db.execute(
            "INSERT INTO restoration_jobs (project_id, media_id, type, status, params, source_path, created_at) "
            "VALUES (?,?,?,'queued',?,?,?)",
            media["project_id"], media["id"], job_type, json.dumps(params), media["path"], now())
        self.db.log("queued", job_id, media["project_id"])
        self._changed(job_id)
        self._wake.set()
        return self.get(job_id)

    def cancel(self, job_id):
        with self._lock:
            job = self.get(job_id)
            if job["status"] not in UNFINISHED:
                return False
            if self._current == job_id:
                self._cancelled.add(job_id)
                if self._proc:
                    self._proc.kill()
                return True  # the queue thread records the result once the worker is gone
            self._update(job_id, status="cancelled", finished_at=now())
            self.store().remove(job_id)
            self.db.log("cancelled", job_id)
            return True

    def pause(self, job_id):
        """Stops a running job but keeps its finished parts, so it can be resumed later."""
        with self._lock:
            if self._current != job_id or self.get(job_id)["type"] != "video_restore":
                return False
            self._paused.add(job_id)
            if self._proc:
                self._proc.kill()
            return True

    def resume(self, job_id):
        with self._lock:
            if self.get(job_id)["status"] not in ("interrupted", "failed", "cancelled"):
                return False
            self._update(job_id, status="queued", error=None, error_code=None, note=None, finished_at=None)
        self.db.log("resumed", job_id)
        self._wake.set()
        return True

    # --- queue thread ---

    def _update(self, job_id, **fields):
        cols = ",".join(f"{k}=?" for k in fields)
        self.db.execute(f"UPDATE restoration_jobs SET {cols} WHERE id=?", *fields.values(), job_id)
        self._changed(job_id)

    def _changed(self, job_id):
        self.notify({"type": "job", "job": self.get(job_id)})

    def _loop(self):
        while not self._stop:
            with self._lock:
                job = self.db.one("SELECT id FROM restoration_jobs WHERE status='queued' AND location<>'CLOUD' ORDER BY id LIMIT 1")
                if job:
                    self._current = job["id"]
                    self._update(job["id"], status="running", started_at=now())
            if not job:
                self._wake.wait()
                self._wake.clear()
                continue
            job_id = job["id"]
            try:
                result = self._run(self.get(job_id, full=True))
            except StorageError as e:
                result = {"error": str(e), "code": "INSUFFICIENT_STORAGE"}
            except JobError as e:
                result = {"error": str(e), "code": e.code}
            except Exception as e:
                log.exception("job %s", job_id)
                result = {"error": f"{type(e).__name__}: {e}"}
            if "output" in result and not (Path(result["output"]).is_file() and Path(result["output"]).stat().st_size):
                result = {"error": "The result file is missing or empty.", "code": "OUTPUT_INVALID"}
            self._finish(job_id, result)

    def _finish(self, job_id, result):
        if self._stop and "output" not in result:
            return  # stays "running" in the database, so the next start marks it interrupted
        if job_id in self._paused and "output" not in result:
            with self._lock:
                self._current = None
                self._paused.discard(job_id)
                self.db.log("paused", job_id)
                self._update(job_id, status="interrupted", note="Paused.")
            return
        if result.get("output") and self.on_done:
            try:
                self.on_done(self.get(job_id, full=True), result)
            except Exception as e:
                result = {"error": f"{type(e).__name__}: {e}"}
        if "output" in result:
            self._learn(job_id, result["stats"].get("seconds"))
        note = {}
        try:  # before the status changes, so an ended job never has files left
            self.store().remove(job_id)
        except OSError as e:
            note = {"note": f"Temporary files could not be deleted yet: {e}"}
        with self._lock:
            self._current = None
            if "output" in result:  # a finished result wins over a late cancel
                status = {"status": "done", "progress": 1, "output_path": result["output"],
                          "stats": json.dumps(result["stats"])}
            elif job_id in self._cancelled:
                status = {"status": "cancelled", "progress": 0}
            else:
                status = {"status": "failed", "error": result["error"],
                          "error_code": result.get("code", "PROCESSING_FAILED")}
            self._cancelled.discard(job_id)
            self._paused.discard(job_id)
            self.db.log(status["status"], job_id, detail=status.get("error"))
            log.info("job %s %s %s", job_id, status["status"], status.get("error_code", ""))
            self._update(job_id, **status, **note, finished_at=now())

    def _learn(self, job_id, took):
        job = self.get(job_id, full=True)
        media = self.db.one("SELECT width, height, info FROM media_files WHERE id=?", job["media_id"])
        # The time of the second half says nothing about the whole.
        if media and not self.db.one("SELECT 1 FROM processing_history WHERE job_id=? AND event='resumed'", job_id):
            facts = {**json.loads(media["info"] or "{}"), **{k: media[k] for k in ("width", "height") if media[k]}}
            forecast.learn(self.db, job["type"], facts, job["params"], took)

    def _provider(self, s, models):
        if s.provider == "cpu" or not any(MODELS[m].gpu for m in models):
            return CPU
        tested = (self.hardware.latest()["inference"] or {}).get("selected")
        return DML if s.provider == "gpu" or tested == DML else CPU

    def check_memory(self, need):
        limit, available = settings_mod.load(self.db).ram_limit_gb, psutil.virtual_memory().available
        if need > limit * GB:
            raise JobError(f"This needs about {need / GB:.1f} GB of memory, above the limit of {limit:g} GB in Settings.", "INSUFFICIENT_RAM")
        if need > available:
            raise JobError(f"This needs about {need / GB:.1f} GB of memory but only {available / GB:.1f} GB is free. "
                           "Close other programs and resume the job.", "INSUFFICIENT_RAM")

    def _run(self, job):
        s = settings_mod.load(self.db)
        task = TASKS[job["type"]]
        params = job["params"]
        if not Path(job["source_path"]).is_file():
            raise JobError("The original file was moved or deleted.", "FILE_MISSING")
        # Colours the AI estimated before are used again, so new settings need no model.
        # Not for photos of a phone or a cloud server's user: nothing of those may stay behind.
        guest = self.colors is None or (self.data / "received").resolve() in Path(job["source_path"]).resolve().parents
        colored = job["type"] == "photo_film" and not params["ai"]
        if not guest and job["type"] == "photo_colorize":
            colored = colorize.kept(self.colors, job["source_path"]) is not None
        elif not guest and job["type"] == "photo_film":
            colored = colored or film.kept(self.colors, job["source_path"], params["layer"]) is not None
        models = {} if colored else {name: self.models.path(name) for name in models_for(job["type"], params)}
        for name, path in models.items():
            if not path:
                raise JobError(f"This needs the {self.models.items[name]['name']} model. "
                               "Install it, then try again.", "MODEL_MISSING")
        if task.timed:
            w, h = params["info"].get("width"), params["info"].get("height")  # none for sound
            need = task.ram(w, h, params)
        else:
            h, w = load_image(job["source_path"]).shape[:2]
            need = (film if job["type"] == "photo_film" else colorize).ram_bytes_kept(w, h) if colored else task.ram(w, h)
        self.check_memory(need)
        temp = self.store().reserve(job["id"], {"photo_upscale": lambda: upscale.temp_bytes(w, h),
                                                 "video_restore": lambda: movie.temp_bytes(params),
                                                 "audio_restore": lambda: restore.temp_bytes(params)}.get(job["type"], int)())
        out_dir = Path((params.get("export") or {}).get("folder") or self.output_dir(job["project_id"]))

        profile = s.profile
        if profile == "auto":
            profile = self.hardware.latest().get("recommended_profile", "lite")
        spec = {"parent_pid": os.getpid(), "id": job["id"], "type": job["type"],
                "source": job["source_path"], "temp": str(temp), "out_dir": str(out_dir),
                "params": params, "colors": None if guest else str(self.colors), "tile": TILES[profile], "models": {k: str(v) for k, v in models.items()},
                "threads": s.threads or psutil.cpu_count(logical=False) or 1, "ram_limit": int(s.ram_limit_gb * GB)}
        provider = self._provider(s, models)
        code, result = self._work(job["id"], {**spec, "provider": provider})
        if provider != CPU and "output" not in result and code != 1 and not self._stop \
                and job["id"] not in self._cancelled | self._paused:
            self._update(job["id"], note=f"The GPU failed ({result['error']}). Continued on the CPU.")
            log.warning("job %s: GPU failed, continued on the CPU: %s", job["id"], result["error"])
            self.db.log("gpu_fallback", job["id"], detail=result["error"])
            code, result = self._work(job["id"], {**spec, "provider": CPU})
        return result

    def _work(self, job_id, spec):
        """Runs the worker; returns its exit code and {'output', 'stats'} or {'error'}."""
        self._update(job_id, provider=spec["provider"])
        flags = subprocess.CREATE_NO_WINDOW | subprocess.BELOW_NORMAL_PRIORITY_CLASS if os.name == "nt" else 0
        with self._lock:
            if self._stop or job_id in self._cancelled | self._paused:
                return 1, {"error": "stopped"}
            self._proc = subprocess.Popen(
                self.worker_command(), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                text=True, encoding="utf-8", errors="replace", creationflags=flags, cwd=ROOT,
                env={**os.environ, "PYTHONPATH": str(ROOT), "PYTHONIOENCODING": "utf-8"})
        p, tail, result = self._proc, [], {}

        def read_errors():
            for line in p.stderr:
                tail[:] = (tail + [line.strip()])[-5:]
                log.warning("worker %s: %s", job_id, line.rstrip())

        reader = threading.Thread(target=read_errors, daemon=True)
        reader.start()
        try:
            try:
                p.stdin.write(json.dumps(spec) + "\n")
                p.stdin.flush()
            except OSError:
                pass  # it died at once; the exit code below tells why
            for line in p.stdout:
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue  # a library printed something
                if "total" in msg:
                    self.db.execute("UPDATE restoration_jobs SET progress=? WHERE id=?", msg["done"] / msg["total"], job_id)
                    self.notify({"type": "progress", "id": job_id, "progress": msg["done"] / msg["total"], **msg})
                else:
                    result = msg
            code = p.wait()
        finally:
            p.kill()
            with self._lock:
                self._proc = None
            reader.join(2)
            for stream in (p.stdin, p.stdout, p.stderr):
                try:
                    stream.close()
                except OSError:
                    pass
        if not result:
            result = {"error": f"The AI process ended unexpectedly (code {code}). {' '.join(tail)}".strip(),
                      "code": "PROCESSING_FAILED"}
        return code, result

    @staticmethod
    def worker_command():
        return [sys.executable, "-m", "ai_engine.inference.worker"]
