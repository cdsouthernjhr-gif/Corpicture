"""The local API. It listens on 127.0.0.1 only and every request needs the start-up token,
so web pages and other programs on the PC cannot use it."""
import asyncio
import json
import secrets
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import Depends, FastAPI, Header, HTTPException, WebSocket, WebSocketDisconnect
from PIL import Image
from pydantic import BaseModel, Field

from . import hardware, models
from . import settings as settings_mod
from .db import Database, now
from .jobs import JobQueue
from .storage import GB

VERSION = "0.1.0"
ACTIVE = "('queued','running')"


class ProjectIn(BaseModel):
    name: str = Field(min_length=1, max_length=200, pattern=r"\S")
    notes: str = ""


class MediaIn(BaseModel):
    path: str


class JobIn(BaseModel):
    media_id: int
    type: str = Field(pattern="^photo_upscale$")
    scale: int = Field(4, ge=2, le=4)


class ExportIn(BaseModel):
    path: str


class Events:
    """Sends events from any thread to every open WebSocket."""

    def __init__(self):
        self.loop, self.clients = None, set()

    def publish(self, event):
        if self.loop and not self.loop.is_closed():
            self.loop.call_soon_threadsafe(self._send, event)

    def _send(self, event):
        for q in self.clients:
            if q.qsize() < 1000:
                q.put_nowait(event)


def create_app(data, token, scan_on_start=True):
    data = Path(data)
    db = Database(data / "restoreai.db")
    events = Events()
    hw = hardware.HardwareService(db, events.publish)
    models.refresh(db)
    queue = JobQueue(db, hw, data, events.publish)

    def check(given):
        return secrets.compare_digest(given.encode(), token.encode())

    async def require_token(x_restoreai_token: str = Header("")):
        if not check(x_restoreai_token):
            raise HTTPException(401, "missing or wrong token")

    @asynccontextmanager
    async def lifespan(_):
        events.loop = asyncio.get_running_loop()
        queue.start()
        if scan_on_start and not hw.latest()["report"]:
            hw.start_scan()
        yield
        await asyncio.to_thread(queue.stop)
        db.close()

    app = FastAPI(title="RestoreAI Studio", version=VERSION, lifespan=lifespan, docs_url=None, redoc_url=None,
                  openapi_url=None)
    app.state.queue, app.state.db = queue, db
    auth = [Depends(require_token)]

    def project_or_404(project_id):
        return found(db.one("SELECT * FROM projects WHERE id=?", project_id), "project")

    def found(row, what):
        if not row:
            raise HTTPException(404, f"This {what} does not exist.")
        return row

    @app.get("/health", dependencies=auth)
    def health():
        return {"ok": True, "version": VERSION}

    # hardware
    @app.get("/hardware", dependencies=auth)
    def get_hardware():
        return hw.latest()

    @app.post("/hardware/scan", dependencies=auth, status_code=202)
    def scan_hardware():
        hw.start_scan()
        return hw.latest()

    @app.get("/stats", dependencies=auth)
    def stats():
        store = queue.store()
        return {**hardware.live_stats(store.root), "temp_used_gb": round(store.used() / GB, 2),
                "temp_dir": str(store.root)}

    @app.post("/temp/clean", dependencies=auth)
    def clean_temp():
        return {"freed_gb": round(queue.clean_temp() / GB, 2)}

    @app.get("/models", dependencies=auth)
    def get_models():
        return models.listing(db)

    # settings
    @app.get("/settings", dependencies=auth)
    def get_settings():
        return settings_mod.load(db)

    @app.put("/settings", dependencies=auth)
    def put_settings(body: settings_mod.Settings):
        old = settings_mod.load(db)
        if body.temp_dir != old.temp_dir and db.one(
                "SELECT 1 FROM restoration_jobs WHERE status IN ('queued','running','interrupted')"):
            raise HTTPException(409, "Finish or cancel unfinished jobs before moving the temporary folder.")
        settings_mod.save(db, body)
        return body

    # projects
    @app.get("/projects", dependencies=auth)
    def list_projects():
        return db.all("SELECT p.*, (SELECT COUNT(*) FROM media_files m WHERE m.project_id=p.id) AS media_count, "
                      "(SELECT COUNT(*) FROM restoration_jobs j WHERE j.project_id=p.id) AS job_count "
                      "FROM projects p ORDER BY p.updated_at DESC, p.id DESC")

    @app.post("/projects", dependencies=auth, status_code=201)
    def create_project(body: ProjectIn):
        pid = db.execute("INSERT INTO projects (name, notes, created_at, updated_at) VALUES (?,?,?,?)",
                         body.name.strip(), body.notes, now(), now())
        return project_or_404(pid)

    @app.get("/projects/{pid}", dependencies=auth)
    def get_project(pid: int):
        return {**project_or_404(pid),
                "media": db.all("SELECT * FROM media_files WHERE project_id=? ORDER BY id", pid),
                "jobs": [queue.get(r["id"]) for r in
                         db.all("SELECT id FROM restoration_jobs WHERE project_id=? ORDER BY id DESC", pid)]}

    @app.put("/projects/{pid}", dependencies=auth)
    def update_project(pid: int, body: ProjectIn):
        project_or_404(pid)
        db.execute("UPDATE projects SET name=?, notes=?, updated_at=? WHERE id=?",
                   body.name.strip(), body.notes, now(), pid)
        return project_or_404(pid)

    @app.post("/projects/{pid}/duplicate", dependencies=auth, status_code=201)
    def duplicate_project(pid: int):
        p = project_or_404(pid)
        with db.transaction():
            new = db.execute("INSERT INTO projects (name, notes, created_at, updated_at) VALUES (?,?,?,?)",
                             f"{p['name']} (copy)", p["notes"], now(), now())
            db.execute("INSERT INTO media_files (project_id, path, kind, size_bytes, width, height, added_at) "
                       "SELECT ?, path, kind, size_bytes, width, height, ? FROM media_files WHERE project_id=?",
                       new, now(), pid)
            db.execute("INSERT INTO restoration_settings (project_id, job_type, params) "
                       "SELECT ?, job_type, params FROM restoration_settings WHERE project_id=?", new, pid)
        return project_or_404(new)

    @app.delete("/projects/{pid}", dependencies=auth, status_code=204)
    def delete_project(pid: int):
        """Removes the project from the list. Photos, original and restored, stay on disk."""
        project_or_404(pid)
        if db.one(f"SELECT 1 FROM restoration_jobs WHERE project_id=? AND status IN {ACTIVE}", pid):
            raise HTTPException(409, "This project has unfinished jobs. Cancel them first.")
        db.execute("DELETE FROM projects WHERE id=?", pid)
        queue.clean_temp()

    @app.post("/projects/{pid}/export", dependencies=auth)
    def export_project(pid: int, body: ExportIn):
        p, path = get_project(pid), Path(body.path)
        text = json.dumps({"restoreai_project": 1, "name": p["name"], "notes": p["notes"],
                           "media": [m["path"] for m in p["media"]],
                           "settings": db.all("SELECT job_type, params FROM restoration_settings WHERE project_id=?", pid),
                           "jobs": [{k: j[k] for k in ("type", "params", "status", "source_path", "output_path")}
                                    for j in p["jobs"]]}, indent=2, ensure_ascii=False)
        try:
            with open(path, "x", encoding="utf-8") as f:
                f.write(text)
        except FileExistsError:
            raise HTTPException(409, "A file with this name already exists. Choose another name.")
        except OSError as e:
            raise HTTPException(400, f"Cannot write this file: {e}")
        db.execute("INSERT INTO export_records (project_id, path, kind, at) VALUES (?,?,'settings',?)", pid, str(path), now())
        return {"path": str(path)}

    @app.post("/projects/{pid}/media", dependencies=auth, status_code=201)
    def add_media(pid: int, body: MediaIn):
        project_or_404(pid)
        path = Path(body.path)
        if not path.is_absolute() or not path.is_file():
            raise HTTPException(400, "This file does not exist.")
        try:
            with Image.open(path) as im:
                width, height = im.size
                if im.getexif().get(0x0112) in (5, 6, 7, 8):  # stored sideways
                    width, height = height, width
        except (OSError, Image.DecompressionBombError) as e:
            raise HTTPException(415, f"This is not a photo the app can read: {e}")
        db.execute("INSERT INTO media_files (project_id, path, kind, size_bytes, width, height, added_at) "
                   "VALUES (?,?,'photo',?,?,?,?) ON CONFLICT(project_id, path) DO UPDATE SET "
                   "size_bytes=excluded.size_bytes, width=excluded.width, height=excluded.height",
                   pid, str(path), path.stat().st_size, width, height, now())
        db.execute("UPDATE projects SET updated_at=? WHERE id=?", now(), pid)
        return db.one("SELECT * FROM media_files WHERE project_id=? AND path=?", pid, str(path))

    # jobs
    @app.get("/jobs", dependencies=auth)
    def list_jobs():
        return queue.list()

    @app.post("/jobs", dependencies=auth, status_code=201)
    def add_job(body: JobIn):
        media = found(db.one("SELECT * FROM media_files WHERE id=?", body.media_id), "photo")
        params = {"scale": body.scale}
        db.execute("INSERT INTO restoration_settings (project_id, job_type, params) VALUES (?,?,?) "
                   "ON CONFLICT(project_id, job_type) DO UPDATE SET params=excluded.params",
                   media["project_id"], body.type, json.dumps(params))
        return queue.add(media, body.type, params)

    @app.post("/jobs/{jid}/cancel", dependencies=auth)
    def cancel_job(jid: int):
        found(queue.get(jid), "job")
        if not queue.cancel(jid):
            raise HTTPException(409, "This job has already ended.")
        return queue.get(jid)

    @app.post("/jobs/{jid}/resume", dependencies=auth)
    def resume_job(jid: int):
        found(queue.get(jid), "job")
        if not queue.resume(jid):
            raise HTTPException(409, "This job cannot be resumed now.")
        return queue.get(jid)

    @app.websocket("/events")
    async def event_stream(ws: WebSocket):
        if not check(ws.headers.get("x-restoreai-token", "")):
            await ws.close(1008)
            return
        await ws.accept()
        q = asyncio.Queue()
        events.clients.add(q)

        async def closed():
            while True:
                await ws.receive_text()

        gone = asyncio.create_task(closed())
        try:
            while True:
                item = asyncio.create_task(q.get())
                await asyncio.wait({item, gone}, return_when=asyncio.FIRST_COMPLETED)
                if gone.done():
                    item.cancel()
                    break
                await ws.send_json(item.result())
        except (WebSocketDisconnect, RuntimeError):
            pass
        finally:
            gone.cancel()
            await asyncio.gather(gone, return_exceptions=True)
            events.clients.discard(q)

    return app
