"""Work from phones: receives files in pieces, starts the job, and gives the result back in pieces."""
import hashlib
import json
import logging
import re
import shutil
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path

import psutil
from fastapi import HTTPException
from pydantic import BaseModel, Field

from ai_engine.core.clock import now
from ai_engine.core.errors import JobError
from ai_engine.inference.tasks import TASKS, models_for

from ..processing import forecast
from ..storage.temp import GB

log = logging.getLogger("restoreai.bridge")
CHUNK = 4 * 1024 * 1024
KINDS = {  # largest file and the endings that are accepted; the content is checked too
    "photo": (GB, {".jpg", ".jpeg", ".png", ".webp", ".bmp", ".tif", ".tiff"}),
    "audio": (8 * GB, {".wav", ".mp3", ".m4a", ".aac", ".flac", ".ogg", ".opus", ".amr", ".3gp", ".wma", ".mka"}),
    "video": (100 * GB, {".mp4", ".mov", ".avi", ".mkv", ".mpg", ".mpeg", ".wmv", ".m4v", ".webm", ".3gp", ".vob", ".mts"})}
TYPES = {"photo_upscale": "photo", "photo_repair": "photo", "photo_colorize": "photo", "photo_face": "photo",
         "photo_edit": "photo", "audio_restore": "audio", "video_restore": "video"}
SPARE = 2 * GB
OPEN = ("uploading", "preparing", "working")


def _delete(path, patience=5):
    """Windows refuses to delete a file while something reads it, such as the last piece on its way or a virus scanner."""
    ends = time.monotonic() + patience
    while True:
        try:
            return path.unlink(missing_ok=True)
        except PermissionError:
            if time.monotonic() > ends:
                raise JobError(f"{path.name} is open in another program, so it could not be deleted.", "BUSY")
            time.sleep(0.1)


class UploadIn(BaseModel):
    key: str = Field(pattern="^[A-Za-z0-9_-]{8,100}$")  # made by the phone; the same key continues the same work
    name: str = Field(min_length=1, max_length=255)
    kind: str = Field(pattern="^(photo|audio|video)$")
    size: int = Field(gt=0)
    sha256: str = Field(pattern="^[0-9a-f]{64}$")
    type: str = Field(max_length=40)
    params: dict = {}


class PlanIn(BaseModel):
    """Work the phone thinks about. Only facts of the file are sent, not the file or its name."""
    ending: str = Field(pattern=r"^\.[A-Za-z0-9]{1,8}$")
    kind: str = Field(pattern="^(photo|audio|video)$")
    size: int = Field(gt=0)
    type: str = Field(max_length=40)
    params: dict = {}
    width: int | None = Field(None, gt=0, le=100_000)
    height: int | None = Field(None, gt=0, le=100_000)
    seconds: float | None = Field(None, ge=0, le=1e7)
    frames: int | None = Field(None, ge=0, le=10**9)


def safe_name(name):
    """Only the last part, without characters or names that Windows treats specially."""
    name = re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", name.replace("\\", "/").rsplit("/", 1)[-1]).strip(" .")
    stem, dot, end = name.rpartition(".")
    stem = (stem if dot else name)[:100].strip(" .") or "file"
    if re.fullmatch(r"(?i)(con|prn|aux|nul|com\d|lpt\d)(\..*)?", stem):
        stem = f"_{stem}"
    return f"{stem}.{end[:8]}" if dot else stem


def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while block := f.read(1 << 20):
            h.update(block)
    return h.hexdigest()


class Transfers:
    """actions has the functions of the local API that this needs; everything a phone starts goes through them.
    Slow steps (checking large files, reading them for the first time) run one after another in the background."""

    def __init__(self, db, queue, data, actions, keep, changed, service=None):
        self.service = service  # the limits of a cloud server
        self.db, self.queue, self.actions, self.keep, self.changed = db, queue, actions, keep, changed
        self.root = Path(data) / "received"
        self.locks, self.lock = {}, threading.Lock()
        self.sums = {}  # job: (bytes, running checksum), so that a large file is not read again at the end
        self.background, self.digesting = ThreadPoolExecutor(1, "bridge"), set()

    def start(self):
        """Goes on where the last run of the app ended."""
        old = (datetime.now(timezone.utc) - timedelta(days=7)).isoformat(timespec="seconds")
        for row in self.db.all("SELECT * FROM bridge_jobs WHERE status='uploading' AND changed_at<?", old):
            self._end(row, "cancelled", "The phone did not continue this upload.")
        for row in self.db.all("SELECT id FROM bridge_jobs WHERE status='preparing'"):
            self._later(row["id"])

    def stop(self):
        self.background.shutdown(wait=True, cancel_futures=True)

    def _set(self, row, **fields):
        fields["changed_at"] = now()
        self.db.execute(f"UPDATE bridge_jobs SET {','.join(f'{k}=?' for k in fields)} WHERE id=?", *fields.values(), row["id"])
        row.update(fields)
        self.changed()

    def _own(self, device, key):
        row = self.db.one("SELECT * FROM bridge_jobs WHERE device_id=? AND job_key=?", device["id"], key)
        if not row:
            raise JobError("The PC does not know this job any more.", "NOT_FOUND")
        return row

    def _busy(self, row):
        with self.lock:
            return self.locks.setdefault(row["id"], threading.RLock())

    def _missing(self, job_type, engine_params):
        return [self.queue.models.items[m]["name"] for m in models_for(job_type, engine_params) if not self.queue.models.path(m)]

    def functions(self):
        """What this PC can do for a phone, and the models that are missing for it."""
        speech = {"sound": {"noise": "speech", "strength": 1}, "scenes": []}
        return {t: {"ready": not (gone := self._missing(t, speech)), "missing": gone} for t in TYPES}

    def free(self):
        self.root.mkdir(parents=True, exist_ok=True)
        return shutil.disk_usage(self.root).free

    # --- requests of a phone; each one only reaches the work of that phone ---

    def _allowed(self, body, ending):
        """Refuses work this PC cannot do. Returns the settings with their defaults, and as the engine needs them."""
        if TYPES.get(body.type) != body.kind:
            raise JobError("The PC cannot do this work for a phone.", "NOT_SUPPORTED")
        limit, endings = KINDS[body.kind]
        if ending.lower() not in endings:
            raise JobError(f"The PC cannot read this kind of file ({ending or 'no ending'}).", "UNSUPPORTED_FILE")
        if body.size > limit:
            raise JobError(f"This file is larger than the limit of {limit // GB} GB.", "FILE_TOO_LARGE")
        params, engine_params = self.actions.check(body.type, body.params)
        missing = self._missing(body.type, engine_params)
        if missing:
            raise JobError(f"The PC needs the {missing[0]} model for this. Download it on the PC first.", "MODEL_MISSING")
        waiting = self.db.one("SELECT COALESCE(SUM(size_bytes-received_bytes),0) AS b, COUNT(*) AS n FROM bridge_jobs WHERE status='uploading'")
        if waiting["n"] >= 50:
            raise JobError("The PC has too many unfinished uploads. Cancel some first.", "BUSY")
        if self.free() < body.size * 2 + waiting["b"] + SPARE:  # the file, a result of about the same size, and some air
            raise JobError("The PC does not have enough free disk space for this file.", "INSUFFICIENT_STORAGE")
        return params, engine_params

    def plan(self, body):
        """What this work would mean for the PC right now. Nothing is started."""
        out = {"problem": None, "code": None, "seconds": None, "basis": None, "ram_bytes": None, "disk_free_bytes": self.free(),
               "ram_free_bytes": psutil.virtual_memory().available, "cpu_percent": psutil.cpu_percent(0.3),
               "waiting": self.db.one("SELECT COUNT(*) AS n FROM restoration_jobs WHERE status IN ('queued','running') "
                                      "AND location<>'CLOUD'")["n"]}
        try:
            _, params = self._allowed(body, body.ending)
            facts = body.model_dump(include={"width", "height", "seconds", "frames"})
            if body.kind == "audio" or body.width and body.height:
                task = TASKS[body.type]
                need = task.ram(body.width, body.height, *([params] if task.timed else []))
                out["ram_bytes"] = need
                self.queue.check_memory(need)
            out["seconds"], out["basis"] = forecast.seconds(self.db, self.queue.hardware, body.type, facts, params)
            if self.service:
                out |= {"cost": self.service.cost(out["seconds"]), "currency": self.service.config.currency}
                self.service.allow(out["seconds"])
        except JobError as e:
            out |= {"problem": str(e), "code": e.code}
        return out

    def create(self, device, body):
        """Starts an upload, or tells how far an earlier one came. The work is checked before any byte is sent."""
        row = self.db.one("SELECT * FROM bridge_jobs WHERE device_id=? AND job_key=?", device["id"], body.key)
        if row and row["sha256"] != body.sha256:
            raise JobError("The file on the phone has changed. Start a new job.", "FILE_CHANGED")
        if row and row["status"] in ("cancelled", "failed"):  # nothing of it is left, so it starts again
            self.db.execute("DELETE FROM bridge_jobs WHERE id=?", row["id"])
        elif row:
            if row["job_id"] and row["status"] == "working":
                self.queue.resume(row["job_id"])
            return self.state(device, body.key)
        if self.service:
            self.service.allow(None)
        name = safe_name(body.name)
        params, _ = self._allowed(body, Path(name).suffix)
        self.db.execute("INSERT INTO bridge_jobs (device_id, device_name, job_key, name, kind, type, params, size_bytes, sha256, status, "
                        "created_at, changed_at) VALUES (?,?,?,?,?,?,?,?,?,'uploading',?,?)", device["id"], device["name"], body.key, name,
                        body.kind, body.type, json.dumps(params), body.size, body.sha256, now(), now())
        row = self._own(device, body.key)
        folder = self.root / str(row["id"])
        folder.mkdir(parents=True, exist_ok=True)
        self._set(row, path=str(folder / name))
        return self.state(device, body.key)

    def receive(self, device, key, offset, data):
        """One piece. An answer that got lost is no problem: the phone hears here where to go on."""
        with self._busy(self._own(device, key)):
            row = self._own(device, key)
            if row["status"] != "uploading":
                return {"received": row["received_bytes"]}
            part = Path(row["path"] + ".part")
            have = min(row["received_bytes"], part.stat().st_size if part.is_file() else 0)
            if offset != have or not data:
                return {"received": have}
            if have + len(data) > row["size_bytes"]:
                raise JobError("The phone sent more than it announced.", "INVALID_INPUT")
            if self.free() < SPARE // 2:
                raise JobError("The disk of the PC is full.", "INSUFFICIENT_STORAGE")
            part.parent.mkdir(parents=True, exist_ok=True)
            with open(part, "r+b" if part.is_file() else "wb") as f:
                f.seek(have)
                f.write(data)
                f.truncate()
            known, running = self.sums.pop(row["id"], (0, hashlib.sha256()))
            if known == have:
                running.update(data)
                self.sums[row["id"]] = have + len(data), running
            have += len(data)
            self._set(row, received_bytes=have)
            if have == row["size_bytes"]:
                self._set(row, status="preparing")
                self._later(row["id"])
        return {"received": have}

    def state(self, device, key):
        row = self._own(device, key)
        out = {"status": {"preparing": "queued"}.get(row["status"], row["status"]), "received": row["received_bytes"],
               "size": row["size_bytes"], "progress": 0.0, "note": None, "error": row["error"], "error_code": row["error_code"],
               "can_pause": False}
        if row["status"] != "working":
            return out
        job = self.queue.get(row["job_id"])
        if not job:
            self._end(row, "failed", "The job was deleted on the PC.", "NOT_FOUND")
            return self.state(device, key)
        out |= {k: job[k] for k in ("status", "progress", "note", "error", "error_code")}
        out["can_pause"] = job["type"] == "video_restore" and job["status"] == "running"
        if job["status"] == "done":
            path = Path(job["output_path"])
            if not path.is_file():
                self._end(row, "failed", "The result was moved or deleted on the PC.", "FILE_MISSING")
                return self.state(device, key)
            if row["result_sha256"] and row["result_bytes"] == path.stat().st_size:
                began, ended = (datetime.fromisoformat(job[k]) for k in ("started_at", "finished_at"))
                out |= {"result": {"name": path.name, "size": row["result_bytes"], "sha256": row["result_sha256"]},
                        "seconds": (ended - began).total_seconds()}
                if self.service:
                    out |= {"cost": self.service.cost(out["seconds"]), "currency": self.service.config.currency}
            else:
                out["status"] = "running"
                self._later(row["id"])
        return out

    def result_piece(self, device, key, offset):
        row = self._own(device, key)
        job = self.queue.get(row["job_id"]) if row["status"] == "working" else None
        if not job or job["status"] != "done" or not Path(job["output_path"]).is_file():
            raise JobError("There is no result.", "NOT_FOUND")
        with open(job["output_path"], "rb") as f:
            f.seek(offset)
            return f.read(CHUNK)

    def pause(self, device, key):
        row = self._own(device, key)
        if row["status"] != "working" or not self.queue.pause(row["job_id"]):
            raise JobError("This job cannot be paused now.", "BUSY")
        return self.state(device, key)

    def cancel(self, device, key):
        """Stops the work, whatever it is doing, and deletes what was sent."""
        self.close(self._own(device, key), "cancelled")

    def received(self, device, key):
        """The phone has checked and saved the result. The files stay here only if the user of the PC wants that."""
        row = self._own(device, key)
        if row["status"] == "working" and self.queue.get(row["job_id"])["status"] == "done":
            self._end(row, "delivered", files=not self.keep())

    # --- the PC ---

    def close(self, row, status, error=None):
        with self._busy(row):  # a piece that is being written ends first
            row = self.db.one("SELECT * FROM bridge_jobs WHERE id=?", row["id"])
            if row["status"] in OPEN:
                self._end(row, status, error)

    def forget_device(self, device_id):
        """A removed phone: its unfinished work stops and its files are deleted."""
        for row in self.db.all("SELECT * FROM bridge_jobs WHERE device_id=? AND finished_at IS NULL", device_id):
            self.close(row, "cancelled", "The phone was removed.")

    def on_event(self, event):
        """Called for every change in the queue, also from inside its lock, so this only makes a note."""
        job = event.get("job")
        if job and job["status"] in ("done", "failed", "cancelled"):
            for row in self.db.all("SELECT id FROM bridge_jobs WHERE status IN ('preparing','working') AND media_id=?", job["media_id"]):
                self._later(row["id"])

    def _later(self, row_id):
        if row_id not in self.digesting:
            self.digesting.add(row_id)
            try:
                self.background.submit(self._step, row_id)
            except RuntimeError:
                pass  # the app is closing; the next start goes on

    def _step(self, row_id):
        """The next step of a job: check the file, add it to a project, start the work, or check the result."""
        self.digesting.discard(row_id)
        with self._busy({"id": row_id}):
            row = self.db.one("SELECT * FROM bridge_jobs WHERE id=?", row_id)
            try:
                if row and row["status"] == "preparing":
                    if row["media_id"] or self._accept(row):
                        self._begin(row)
                elif row and row["status"] == "working":
                    self._measure(row)
            except (JobError, HTTPException) as e:
                self._end(row, "failed", e.detail if isinstance(e, HTTPException) else str(e), getattr(e, "code", "UNSUPPORTED_FILE"))
            except Exception as e:
                log.exception("bridge job %s", row_id)
                self._end(row, "failed", f"{type(e).__name__}: {e}", "PROCESSING_FAILED")

    def _accept(self, row):
        path = Path(row["path"])
        part = Path(row["path"] + ".part")
        if part.is_file():
            known, running = self.sums.pop(row["id"], (0, None))
            if (running.hexdigest() if known == row["size_bytes"] else digest(part)) != row["sha256"]:
                part.unlink()
                self._set(row, status="uploading", received_bytes=0)  # the phone sees this and sends it again
                log.warning("bridge job %s: damaged on the way", row["id"])
                return False
            part.replace(path)
        title = f"From {row['device_name']}"
        project = self.db.one("SELECT id FROM projects WHERE name=? ORDER BY id LIMIT 1", title) or self.actions.create_project(title)
        self._set(row, project_id=project["id"])
        media = self.actions.add_media(project["id"], str(path), row["type"] == "audio_restore")
        self._set(row, media_id=media["id"])
        if media["kind"] != row["kind"]:
            raise JobError("The content of this file is not what its name says.", "UNSUPPORTED_FILE")
        return True

    def _begin(self, row):
        """A video starts when its scenes are known; until then this comes again after each change in the queue."""
        if row["type"] == "video_restore" and not self.db.one("SELECT 1 FROM scene_segments WHERE media_id=?", row["media_id"]):
            last = self.db.one("SELECT * FROM restoration_jobs WHERE media_id=? AND type='video_scenes' ORDER BY id DESC", row["media_id"])
            if last and last["status"] in ("failed", "cancelled"):
                raise JobError(last["error"] or "The search for scenes was cancelled.", last["error_code"] or "PROCESSING_FAILED")
            return
        job = self.actions.start(row["type"], row["media_id"], json.loads(row["params"]))
        self.db.execute("UPDATE restoration_jobs SET device_id=? WHERE id=?", row["device_id"], job["id"])
        self._set(row, status="working", job_id=job["id"])

    def _measure(self, row):
        job = self.queue.get(row["job_id"])
        path = Path(job["output_path"] or "") if job else None
        if path and job["status"] == "done" and path.is_file() and not row["result_sha256"]:
            self._set(row, result_name=path.name, result_bytes=path.stat().st_size, result_sha256=digest(path))

    def _end(self, row, status, error=None, code=None, files=True):
        if files:
            self._remove_files(row)
        self.sums.pop(row["id"], None)
        self._set(row, status=status, error=error, error_code=code, finished_at=now())
        log.info("bridge job %s %s %s", row["id"], status, code or "")

    def _remove_files(self, row):
        """Deletes the received copy, its results and its place in the project list. Nothing else on the PC.
        If the user of the PC also worked with this file, all of it stays."""
        if row["media_id"]:
            if self.db.one("SELECT 1 FROM restoration_jobs WHERE media_id=? AND device_id IS NULL AND type<>'video_scenes' "
                           "AND id IS NOT ?", row["media_id"], row["job_id"]):
                if row["job_id"]:
                    self.queue.cancel(row["job_id"])
                return
            for job in self.db.all("SELECT * FROM restoration_jobs WHERE media_id=?", row["media_id"]):
                self.queue.cancel(job["id"])
                ends = time.monotonic() + 15
                while self.db.one("SELECT 1 FROM restoration_jobs WHERE id=? AND status IN ('queued','running')", job["id"]):
                    if time.monotonic() > ends:
                        raise JobError("The running job did not stop.", "BUSY")
                    time.sleep(0.05)
                job = self.db.one("SELECT * FROM restoration_jobs WHERE id=?", job["id"])
                out = Path(job["output_path"]) if job["output_path"] else None
                if out and out.is_relative_to(self.queue.output_dir(row["project_id"])):
                    _delete(out)
                self.db.execute("DELETE FROM restoration_jobs WHERE id=?", job["id"])
            if self.db.one("SELECT 1 FROM media_files WHERE id=?", row["media_id"]):
                self.actions.remove_media(row["media_id"])
        self.db.execute("DELETE FROM projects WHERE id=? AND name=? AND notes='' AND NOT EXISTS (SELECT 1 FROM media_files "
                        "WHERE project_id=projects.id) AND NOT EXISTS (SELECT 1 FROM restoration_jobs WHERE project_id=projects.id)",
                        row["project_id"], f"From {row['device_name']}")
        for file in list((self.root / str(row["id"])).glob("*")):
            _delete(file)
        shutil.rmtree(self.root / str(row["id"]), ignore_errors=True)
