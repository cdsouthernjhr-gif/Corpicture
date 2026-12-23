"""The local API. It listens on 127.0.0.1 only and every request needs the start-up token,
so web pages and other programs on the PC cannot use it."""
import asyncio
import base64
import io
import json
import shutil
import secrets
from contextlib import asynccontextmanager
from pathlib import Path

import numpy as np
from fastapi import Depends, FastAPI, Header, HTTPException, WebSocket, WebSocketDisconnect
from fastapi.exceptions import RequestValidationError
from PIL import Image, UnidentifiedImageError
from pydantic import BaseModel, Field, ValidationError, field_validator

from ai_engine.core.clock import now
from ai_engine.core.imaging import JobError, load_image
from ai_engine.image import faces, repair
from ai_engine.model_manager.store import ModelError, ModelStore
from ai_engine.video import media as video

from ..processing import hardware
from ..processing.jobs import JobQueue
from ..storage import settings as settings_mod
from ..storage.db import Database
from ..storage.temp import GB
from .video_routes import add_video_routes

VERSION = "0.1.0"
ACTIVE = "('queued','running')"


class ProjectIn(BaseModel):
    name: str = Field(min_length=1, max_length=200, pattern=r"\S")
    notes: str = ""


class MediaIn(BaseModel):
    path: str


class Stroke(BaseModel):
    points: list[float] = Field(min_length=2, max_length=20000)  # x, y, x, y ... in photo pixels
    width: float = Field(ge=1, le=5000)
    erase: bool = False

    @field_validator("points")
    @classmethod
    def pairs(cls, v):
        if len(v) % 2 or any(not -1e5 < p < 1e5 for p in v):
            raise ValueError("must be x, y pairs inside the photo")
        return v


class UpscaleParams(BaseModel):
    scale: int = Field(4, ge=1, le=4)  # 1 cleans the photo and keeps its size


class RepairParams(BaseModel):
    auto: bool = False
    sensitivity: float = Field(0.5, ge=0, le=1)
    strokes: list[Stroke] = Field([], max_length=2000)


class ColorizeParams(BaseModel):
    strength: float = Field(0.8, ge=0, le=1.5)
    warmth: float = Field(0, ge=-1, le=1)


class FaceParams(BaseModel):
    strength: float = Field(0.8, ge=0, le=1)
    faces: list[int] | None = Field(None, max_length=200)  # positions in the /faces answer; None: all but small ones


class ColorStroke(Stroke):
    color: str = Field("#000000", pattern="^#[0-9a-f]{6}$")


class TintParams(BaseModel):
    strength: float = Field(1, ge=0, le=1)
    strokes: list[ColorStroke] = Field([], max_length=2000)


PARAMS = {"photo_upscale": UpscaleParams, "photo_repair": RepairParams, "photo_colorize": ColorizeParams,
          "photo_face": FaceParams, "photo_tint": TintParams}


class JobIn(BaseModel):
    media_id: int
    type: str = Field(pattern="^(photo_upscale|photo_repair|photo_colorize|photo_face|photo_tint)$")
    params: dict = {}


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
    models = ModelStore(db, data, events.publish)
    queue = JobQueue(db, hw, models, data, events.publish)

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
    app.state.queue, app.state.db, app.state.models = queue, db, models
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
        return models.listing()

    def model_action(mid, action):
        if mid not in models.items:
            raise HTTPException(404, "This model does not exist.")
        try:
            action(mid)
        except ModelError as e:
            raise HTTPException(409, str(e))
        return models.listing()

    @app.post("/models/{mid}/install", dependencies=auth, status_code=202)
    def install_model(mid: str):
        """The app asks the user first: this downloads a large file."""
        return model_action(mid, models.install)

    @app.post("/models/{mid}/cancel", dependencies=auth)
    def cancel_model(mid: str):
        return model_action(mid, models.cancel)

    @app.delete("/models/{mid}", dependencies=auth)
    def remove_model(mid: str):
        if db.one("SELECT 1 FROM restoration_jobs WHERE status='running'"):
            raise HTTPException(409, "Wait until the current job has ended.")
        return model_action(mid, models.remove)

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
            db.execute("INSERT INTO media_files (project_id, path, kind, size_bytes, width, height, added_at, info) "
                       "SELECT ?, path, kind, size_bytes, width, height, ?, info FROM media_files WHERE project_id=?",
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
        videos = db.all("SELECT id FROM media_files WHERE project_id=? AND kind='video'", pid)
        db.execute("DELETE FROM projects WHERE id=?", pid)
        for v in videos:  # only small pictures the app made for its own use
            shutil.rmtree(data / "video" / f"media-{v['id']}", ignore_errors=True)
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
        kind, info = "photo", None
        try:
            with Image.open(path) as im:
                width, height = im.size
                if im.getexif().get(0x0112) in (5, 6, 7, 8):  # stored sideways
                    width, height = height, width
        except UnidentifiedImageError:
            try:
                info = video.probe(path)
            except JobError as e:
                raise HTTPException(415, f"This is not a photo or video the app can read. {e}")
            kind, width, height = "video", info["width"], info["height"]
        except (OSError, Image.DecompressionBombError) as e:
            raise HTTPException(415, f"This photo cannot be read: {e}")
        # A result made from a video frame still belongs to that frame.
        origin = db.one("SELECT m.frame_of, m.frame_index FROM restoration_jobs j JOIN media_files m ON m.id=j.media_id "
                        "WHERE j.output_path=? AND m.frame_of IS NOT NULL", str(path)) or {}
        db.execute("INSERT INTO media_files (project_id, path, kind, size_bytes, width, height, added_at, info, "
                   "frame_of, frame_index) VALUES (?,?,?,?,?,?,?,?,?,?) ON CONFLICT(project_id, path) DO UPDATE SET "
                   "size_bytes=excluded.size_bytes, width=excluded.width, height=excluded.height",
                   pid, str(path), kind, path.stat().st_size, width, height, now(), json.dumps(info) if info else None,
                   origin.get("frame_of"), origin.get("frame_index"))
        db.execute("UPDATE projects SET updated_at=? WHERE id=?", now(), pid)
        media = db.one("SELECT * FROM media_files WHERE project_id=? AND path=?", pid, str(path))
        if kind == "video":
            find_scenes(media)
        return media

    @app.post("/media/{mid}/damage", dependencies=auth)
    def suggest_damage(mid: int, body: RepairParams):
        """Automatically found scratches as a small transparent PNG, for the user to check."""
        media = found(db.one("SELECT * FROM media_files WHERE id=?", mid), "photo")
        try:
            mask = repair.find_damage(load_image(media["path"]), body.sensitivity)
        except JobError as e:
            raise HTTPException(400, str(e))
        rgba = np.zeros((*mask.shape, 4), np.uint8)
        rgba[mask > 0] = (255, 40, 40, 255)
        im = Image.fromarray(rgba)
        im.thumbnail((1600, 1600), Image.NEAREST)
        buf = io.BytesIO()
        im.save(buf, "PNG")
        return {"png": base64.b64encode(buf.getvalue()).decode(), "marked": round(float((mask > 0).mean()), 4)}

    @app.get("/media/{mid}/faces", dependencies=auth)
    def find_faces(mid: int):
        media = found(db.one("SELECT * FROM media_files WHERE id=?", mid), "photo")
        try:
            return faces.detect(load_image(media["path"]))
        except JobError as e:
            raise HTTPException(400, str(e))

    find_scenes = add_video_routes(app, auth, db, queue, data, found)

    # jobs
    @app.get("/jobs", dependencies=auth)
    def list_jobs():
        return queue.list()

    @app.post("/jobs", dependencies=auth, status_code=201)
    def add_job(body: JobIn):
        media = found(db.one("SELECT * FROM media_files WHERE id=? AND kind='photo'", body.media_id), "photo")
        try:
            params = PARAMS[body.type](**body.params).model_dump()
        except ValidationError as e:
            raise RequestValidationError(e.errors(include_context=False, include_url=False))
        remembered = {k: v for k, v in params.items() if k not in ("strokes", "faces")}
        db.execute("INSERT INTO restoration_settings (project_id, job_type, params) VALUES (?,?,?) "
                   "ON CONFLICT(project_id, job_type) DO UPDATE SET params=excluded.params",
                   media["project_id"], body.type, json.dumps(remembered))
        return queue.add(media, body.type, params)

    @app.post("/jobs/{jid}/cancel", dependencies=auth)
    def cancel_job(jid: int):
        found(queue.get(jid), "job")
        if not queue.cancel(jid):
            raise HTTPException(409, "This job has already ended.")
        return queue.get(jid)

    @app.post("/jobs/{jid}/pause", dependencies=auth)
    def pause_job(jid: int):
        found(queue.get(jid), "job")
        if not queue.pause(jid):
            raise HTTPException(409, "Only a running video job can be paused.")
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
