"""Work in the cloud, followed from this PC: send the file, wait, fetch and check the result, tell the server to delete.

Every job has the time at which the user agreed. Without that nothing is sent. Every step can be repeated, so a lost
connection or a restart only costs the piece that was on its way."""
import json
import logging
import secrets
import shutil
import threading
from pathlib import Path

from ai_engine.core.clock import now
from ai_engine.core.errors import JobError
from windows_engine.device_bridge.transfers import digest, safe_name

from .provider import Offline

log = logging.getLogger("restoreai.cloud")
PIECE = 1 << 20
SPARE = 200 << 20
WAITING = "No connection to the cloud. It goes on by itself when there is one."


class Stopped(Exception):
    pass


class CloudJobs:
    """provider: gives a new connection, or None when the user is not connected. queue: the job list of the app."""

    def __init__(self, db, queue, data, provider, provider_id, notify):
        self.db, self.queue, self.root, self.provider = db, queue, Path(data) / "cloud", provider
        self.provider_id, self.notify = provider_id, notify
        self.wake, self.over, self.lock = threading.Event(), False, threading.RLock()
        self.current, self.stopped, self.patience = None, {}, 15
        self.thread = threading.Thread(target=self._loop, daemon=True)

    def start(self):
        for job in self.db.all("SELECT id FROM restoration_jobs WHERE location='CLOUD' AND status='running'"):
            self.queue._update(job["id"], status="queued")  # the user agreed already, so it goes on
        self.thread.start()

    def stop(self):
        self.over = True
        self.wake.set()
        if self.thread.is_alive():
            self.thread.join(20)

    # --- called by the API ---

    def add(self, media, job_type, params, consent):
        if consent is not True:
            raise JobError("Agree to send this file to the cloud first.", "CONSENT_MISSING")
        with self.db.transaction():
            job_id = self.db.execute(
                "INSERT INTO restoration_jobs (project_id, media_id, type, status, params, source_path, created_at, location) "
                "VALUES (?,?,?,'queued',?,?,?,'CLOUD')", media["project_id"], media["id"], job_type, json.dumps(params), media["path"], now())
            self.db.execute("INSERT INTO cloud_jobs (job_id, provider, remote_id, status, consent_at, size_bytes) VALUES (?,?,?,'waiting',?,?)",
                            job_id, self.provider_id(), f"pc-{secrets.token_urlsafe(18)}", now(), Path(media["path"]).stat().st_size)
        self.db.log("cloud_consent", job_id, media["project_id"])
        self.queue._changed(job_id)
        self.wake.set()
        return self.queue.get(job_id)

    def cancel(self, job_id):
        with self.lock:
            if self.queue.get(job_id)["status"] not in ("queued", "running", "interrupted"):
                return False
            row = self._row(job_id)
            # What never left this PC needs no deleting there.
            self._note(row, status="deleted" if row["status"] == "waiting" else "delete")
            self.stopped[job_id] = "cancelled"
            self.queue._update(job_id, status="cancelled", finished_at=now(), note=None)
            self._forget_files(job_id)
        self.wake.set()
        return True

    def pause(self, job_id):
        if self.current != job_id or self.queue.get(job_id)["type"] != "video_restore":
            return False
        self.stopped[job_id] = "interrupted"
        self.wake.set()
        return True

    def resume(self, job_id):
        job = self.queue.get(job_id)
        if job["status"] in ("failed", "cancelled"):
            raise JobError("Start this work again from the file, so that you can agree to send it.", "CONSENT_MISSING")
        if job["status"] != "interrupted":
            return False
        self.stopped.pop(job_id, None)
        self.queue._update(job_id, status="queued", note=None)
        self.wake.set()
        return True

    def disconnected(self):
        """The server has deleted everything. Open work ends."""
        for job in self.db.all("SELECT id FROM restoration_jobs WHERE location='CLOUD' AND status IN ('queued','running','interrupted')"):
            self.cancel(job["id"])
        self.db.execute("UPDATE cloud_jobs SET status='deleted', deleted_at=? WHERE status IN ('delete','received','waiting')", now())

    # --- the thread ---

    def _row(self, job_id):
        return self.db.one("SELECT * FROM cloud_jobs WHERE job_id=?", job_id)

    def _note(self, row, **fields):
        self.db.execute(f"UPDATE cloud_jobs SET {','.join(f'{k}=?' for k in fields)} WHERE id=?", *fields.values(), row["id"])
        row.update(fields)

    def _forget_files(self, job_id):
        shutil.rmtree(self.root / str(job_id), ignore_errors=True)

    def _loop(self):
        while not self.over:
            wait = None
            try:
                link = self.provider()
                if link:
                    try:
                        wait = self._round(link)
                    finally:
                        link.close()
            except Exception:
                log.exception("cloud")
                wait = self.patience
            if wait != 0:
                self.wake.wait(wait)
                self.wake.clear()

    def _round(self, link):
        """Cleans up, then does one job. Returns how long to wait, or None until something changes."""
        for row in self.db.all("SELECT * FROM cloud_jobs WHERE status IN ('delete','received')"):
            try:
                (link.cancel if row["status"] == "delete" else link.received)(row["remote_id"])
            except Offline:
                break  # the server deletes it by itself after its waiting time, too
            except JobError as e:
                if e.code != "NOT_FOUND":
                    log.warning("cloud job %s: %s", row["job_id"], e.code)
            self._note(row, status="deleted" if row["status"] == "delete" else "done", deleted_at=now())
            self.notify()
        with self.lock:
            job = self.db.one("SELECT id FROM restoration_jobs WHERE location='CLOUD' AND status='queued' ORDER BY id LIMIT 1")
            if not job:
                return self.patience if self.db.one("SELECT 1 FROM cloud_jobs WHERE status IN ('delete','received')") else None
            self.current = job["id"]
            self.stopped.pop(job["id"], None)
        job, row = self.queue.get(job["id"], full=True), self._row(job["id"])
        try:
            result, state = self._run(link, job, row)
            with self.lock:
                self._check(job["id"])
                self._note(row, status="received", seconds=state.get("seconds"), cost=state.get("cost"), currency=state.get("currency"))
                self.queue._update(job["id"], status="done", progress=1, output_path=str(result), note=None, finished_at=now(),
                                   stats=json.dumps({"seconds": round(state.get("seconds") or 0, 1)}))
            self.db.log("done", job["id"])
        except Offline as e:
            log.info("cloud job %s: offline (%s)", job["id"], e)
            with self.lock:
                if not self.stopped.get(job["id"]):
                    self.queue._update(job["id"], status="queued", note=WAITING)
            return self.patience
        except Stopped:
            if self.stopped.get(job["id"]) == "interrupted":
                self.queue._update(job["id"], status="interrupted", note="Paused.")
        except (JobError, OSError) as e:
            with self.lock:
                if not self.stopped.get(job["id"]):
                    code = getattr(e, "code", "PROCESSING_FAILED")
                    self._note(row, status="delete")
                    self.queue._update(job["id"], status="failed", error=str(e), error_code=code, note=None, finished_at=now())
                    self.db.log("failed", job["id"], detail=code)
        finally:
            self.current = None
            if self.queue.get(job["id"]) is None or self.queue.get(job["id"])["status"] in ("done", "failed", "cancelled"):
                self._forget_files(job["id"])
        return 0

    def _check(self, job_id):
        if self.over or self.stopped.get(job_id):
            raise Stopped

    def _pause(self, job_id, seconds):
        self._check(job_id)
        self.wake.wait(seconds)
        self.wake.clear()
        self._check(job_id)

    def _step(self, job, row, status, text, progress=0.0):
        """What is happening now. The progress is that of this step, always from real bytes or the server."""
        with self.lock:  # a cancel at the same moment is never overwritten
            self._check(job["id"])
            if row["status"] != status:
                self._note(row, status=status)
            if (job.get("step"), job["progress"]) != (text, progress):
                job |= {"step": text, "progress": progress, "started_at": job["started_at"] or now()}
                self.queue._update(job["id"], status="running", note=text, progress=progress, started_at=job["started_at"])

    def _run(self, link, job, row):
        source, key = Path(job["source_path"]), row["remote_id"]
        if not source.is_file():
            raise JobError("The original file was moved or deleted.", "FILE_MISSING")
        size = source.stat().st_size
        self._step(job, row, row["status"], "Checking the file")
        params = job["params"]
        work = {"key": key, "name": safe_name(source.name), "kind": job["type"].split("_")[0], "size": size, "sha256": digest(source),
                "type": job["type"], "params": params["sound"] if job["type"] == "audio_restore" else
                {**params, **({"export": {**params["export"], "folder": ""}} if "export" in params else {})}}
        self._check(job["id"])
        state, damaged = link.submit(work), 0
        while True:
            match state["status"]:
                case "uploading":
                    damaged += state["received"] == 0
                    if damaged > 3:
                        raise JobError("The file arrived damaged three times. Check the connection and try again.", "DOWNLOAD_FAILED")
                    self._send(link, job, row, source, size, state["received"])
                case "queued":
                    self._step(job, row, "working", "Waiting in the cloud")
                case "running":
                    self._step(job, row, "working", state["note"] or "Working in the cloud", state["progress"])
                case "done":
                    return self._fetch(link, job, row, state["result"]), state
                case "interrupted":
                    state = link.submit(work)  # paused here earlier, or the server was restarted
                case "delivered":
                    raise JobError("The cloud has already given back this result. Start a new job.", "NOT_FOUND")
                case other:
                    raise JobError(state["error"] or f"The cloud ended this work ({other}).", state["error_code"] or "PROCESSING_FAILED")
            if state["status"] != "uploading":
                try:
                    self._pause(job["id"], 1 if size < 50e6 else 3)
                except Stopped:
                    if self.stopped.get(job["id"]) == "interrupted":
                        try:
                            link.pause(key)
                        except (JobError, Offline):
                            pass  # it goes on there; the result can be fetched later
                    raise
            state = link.state(key)

    def _send(self, link, job, row, source, size, at):
        with open(source, "rb") as f:
            while at < size:
                self._step(job, row, "sending", "Sending to the cloud", round(at / size, 3))
                f.seek(at)
                data = f.read(PIECE)
                if not data:
                    raise JobError("The original file changed while it was sent.", "FILE_CHANGED")
                got = link.send(row["remote_id"], at, data)
                if got < at:
                    return  # the server lost what it had; the state tells where to begin
                at = got

    def _fetch(self, link, job, row, info):
        folder = self.root / str(job["id"])
        folder.mkdir(parents=True, exist_ok=True)
        out = Path((job["params"].get("export") or {}).get("folder") or self.queue.output_dir(job["project_id"]))
        out.mkdir(parents=True, exist_ok=True)
        part = folder / f"{info['sha256'][:16]}.part"  # a part of another result is never continued
        have = part.stat().st_size if part.is_file() else 0
        if min(shutil.disk_usage(folder).free, shutil.disk_usage(out).free) < 2 * (info["size"] - have) + SPARE:
            raise JobError("There is not enough free disk space for the result.", "INSUFFICIENT_STORAGE")
        with open(part, "ab") as f:
            while have < info["size"]:
                self._step(job, row, "fetching", "Fetching the result", round(have / info["size"], 3))
                data = link.fetch(row["remote_id"], have)
                if not data or have + len(data) > info["size"]:
                    raise JobError("The result in the cloud has changed. Try again.", "OUTPUT_INVALID")
                f.write(data)
                have += len(data)
        if digest(part) != info["sha256"]:
            part.unlink()
            raise JobError("The result was damaged on the way.", "DOWNLOAD_FAILED")
        name = Path(safe_name(info["name"]))
        target, n = out / name, 2
        while target.exists():  # nothing is ever overwritten
            target, n = out / f"{name.stem} ({n}){name.suffix}", n + 1
        near = target.with_name(target.name + ".part")
        try:
            shutil.move(part, near)  # may be another disk; the last step is always a rename
            near.replace(target)
        except OSError:
            near.unlink(missing_ok=True)
            raise
        return target
