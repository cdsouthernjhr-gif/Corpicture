"""The local API. It listens on 127.0.0.1 only and every request needs the start-up token,
so web pages and other programs on the PC cannot use it."""
import asyncio
import base64
import io
import json
import logging
import logging.handlers
import secrets
import shutil
from contextlib import asynccontextmanager
from pathlib import Path

import numpy as np
from fastapi import Depends, FastAPI, Header, HTTPException, WebSocket, WebSocketDisconnect
from starlette.exceptions import HTTPException as AnyHTTPException
from fastapi.responses import JSONResponse
from fastapi.exceptions import RequestValidationError
from PIL import Image, UnidentifiedImageError
from pydantic import BaseModel, Field, ValidationError, field_validator, model_validator

from ai_engine.audio import media as audio
from ai_engine.core.clock import now
from ai_engine.core.errors import JobError, explain
from ai_engine.core.imaging import load_image
from ai_engine.image import colorize, edit, faces, film, repair, tint, upscale
from ai_engine.model_manager.store import ModelError, ModelStore
from ai_engine.video import media as video

from cloud.adapter.routes import Cloud, add_cloud_routes
from cloud.job_service.service import Service

from ..device_bridge.routes import Bridge, actions_from, add_bridge_routes
from ..device_bridge.transfers import TYPES, PlanIn
from ..processing import hardware
from ..processing.jobs import JobQueue
from ..storage import portable
from ..storage import settings as settings_mod
from ..storage.db import open_database
from ..storage.temp import GB
from .audio_routes import SoundFacts, SoundIn, SoundParams, add_audio_routes, forget
from .video_routes import VideoIn, add_video_routes

VERSION = "0.11.0"
log = logging.getLogger("restoreai")
ACTIVE = "('queued','running')"


class ProjectIn(BaseModel):
    name: str = Field(min_length=1, max_length=200, pattern=r"\S")
    notes: str = ""


class MediaIn(BaseModel):
    path: str
    sound_only: bool = False  # only the sound of a video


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
    width: int | None = Field(None, ge=16, le=16384)  # a target size, instead of scale
    height: int | None = Field(None, ge=16, le=16384)
    keep_aspect: bool = True


class RepairParams(BaseModel):
    auto: bool = False
    sensitivity: float = Field(0.5, ge=0, le=1)
    strokes: list[Stroke] = Field([], max_length=2000)


class ColorizeParams(BaseModel):
    strength: float = Field(0.8, ge=0, le=1.5)
    saturation: float = Field(0, ge=-1, le=1)
    warmth: float = Field(0, ge=-1, le=1)
    revive: float = Field(0, ge=0, le=1)  # black, white and contrast for a faded photo, and no weak colours
    skin: float = Field(0, ge=0, le=1)  # natural skin on faces that the AI left gray
    version: int | None = Field(None, ge=0, lt=len(colorize.WAYS))  # which estimate of the AI; None: the first good one


class FaceParams(BaseModel):
    strength: float = Field(0.8, ge=0, le=1)
    faces: list[int] | None = Field(None, max_length=200)  # positions in the /faces answer; None: all but small ones


class ColorStroke(Stroke):
    color: str = Field("#000000", pattern="^#[0-9a-f]{6}$")


class TintParams(BaseModel):
    strength: float = Field(1, ge=0, le=1)
    strokes: list[ColorStroke] = Field([], max_length=2000)


class SuggestIn(BaseModel):
    stroke: ColorStroke


class FilmPoint(BaseModel):
    x: float = Field(ge=0, le=1)  # part of the width and height
    y: float = Field(ge=0, le=1)
    kind: str = Field(pattern="^(white|black|skin|color)$")
    size: float | None = Field(None, ge=0.02, le=0.6)  # how far it reaches, as a part of the longest side
    color: str | None = Field(None, pattern="^#[0-9a-f]{6}$")

    @model_validator(mode="after")
    def with_color(self):
        if self.kind == "color" and not self.color:
            raise ValueError("choose a color")
        return self


class FilmParams(BaseModel):
    layer: str = Field("auto", pattern="^(auto|none|red|green|blue)$")  # the color layer that holds no picture
    even: float = Field(0.75, ge=0, le=1)  # the same light in the middle and at the sides
    ai: float = Field(0.8, ge=0, le=1)  # how much of the colors comes from the AI
    skin: float = Field(0.8, ge=0, le=1)
    strength: float = Field(1.1, ge=0, le=2)
    warmth: float = Field(0, ge=-1, le=1)
    contrast: float = Field(0.4, ge=0, le=1)
    dust: float = Field(0.5, ge=0, le=1)  # dust and hairs to remove; more finds more, and more that is no dust
    lines: float = Field(0.5, ge=0, le=1)
    grain: float = Field(0.3, ge=0, le=1)
    points: list[FilmPoint] = Field([], max_length=24)


class EditParams(BaseModel):
    crop: list[float] | None = Field(None, min_length=4, max_length=4)  # x, y, width, height in pixels of the turned photo
    rotate: int = Field(0, ge=0, le=270, multiple_of=90)
    exposure: float = Field(0, ge=-3, le=3)  # stops
    brightness: float = Field(0, ge=-1, le=1)
    contrast: float = Field(0, ge=-1, le=1)
    auto_white_balance: bool = False
    temperature: float = Field(0, ge=-1, le=1)
    tint: float = Field(0, ge=-1, le=1)
    saturation: float = Field(0, ge=-1, le=1)
    sharpness: float = Field(0, ge=0, le=1)
    denoise: float = Field(0, ge=0, le=1)


PARAMS = {"photo_edit": EditParams, "photo_upscale": UpscaleParams, "photo_repair": RepairParams, "photo_colorize": ColorizeParams,
          "photo_face": FaceParams, "photo_tint": TintParams, "photo_film": FilmParams}


class JobIn(BaseModel):
    media_id: int
    type: str = Field(pattern="^(photo_upscale|photo_repair|photo_colorize|photo_face|photo_tint|photo_film|photo_edit)$")
    params: dict = {}


class ExportIn(BaseModel):
    path: str


class ImportIn(BaseModel):
    path: str
    as_copy: bool = False


CODE_OF_STATUS = {404: "NOT_FOUND", 409: "BUSY", 422: "INVALID_INPUT", 400: "INVALID_INPUT", 415: "UNSUPPORTED_FILE"}
STATUS_OF_CODE = {"PROJECT_CONFLICT": 409, "BUSY": 409, "UNSUPPORTED_FILE": 415, "NOT_FOUND": 404}


def start_log(data):
    """Technical details for finding problems. Job numbers only: no file names of the user, no token."""
    folder = data / "logs"
    folder.mkdir(exist_ok=True)
    for old in log.handlers[:]:
        log.removeHandler(old)
        old.close()
    handler = logging.handlers.RotatingFileHandler(folder / "restoreai.log", maxBytes=2_000_000, backupCount=3, encoding="utf-8")
    handler.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(name)s %(message)s"))
    log.addHandler(handler)
    log.setLevel(logging.INFO)
    return handler


def folder_size(path):
    return sum(f.stat().st_size for f in Path(path).rglob("*") if f.is_file()) if Path(path).exists() else 0


def probe_timed(path, sound_only):
    """('video' or 'audio', facts) of a file that is not a photo."""
    try:
        if not sound_only:
            return "video", video.probe(path)
    except JobError:
        pass
    try:
        return "audio", audio.probe(path)
    except JobError as e:
        raise HTTPException(415, str(e) if sound_only else "This is not a photo, video or sound the app can read.")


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


def create_app(data, token, scan_on_start=True, bridge_at=None, cloud=None):
    """bridge_at: host and port of the Device Bridge, for tests. cloud: the Config of a cloud server, see cloud/job_service."""
    data = Path(data)
    handler = start_log(data)
    db, notice = open_database(data)
    if notice:
        log.error(notice)
    log.info("started, version %s", VERSION)
    events = Events()
    hw = hardware.HardwareService(db, events.publish)
    models = ModelStore(db, data, events.publish)
    bridge = service = None

    def job_event(event):
        events.publish(event)
        if service:
            service.on_event(event)
        if bridge:
            bridge.transfers.on_event(event)

    queue = JobQueue(db, hw, models, data, job_event)
    service = Service(db, queue, cloud) if cloud else None
    if cloud:
        queue.colors = None  # a server keeps nothing of its users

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
        await asyncio.to_thread(bridge.start)
        remote.jobs.start()
        yield
        await asyncio.to_thread(remote.jobs.stop)
        await asyncio.to_thread(bridge.stop)
        await asyncio.to_thread(queue.stop)
        db.close()
        log.removeHandler(handler)
        handler.close()

    app = FastAPI(title="RestoreAI Studio", version=VERSION, lifespan=lifespan, docs_url=None, redoc_url=None,
                  openapi_url=None)
    app.state.queue, app.state.db, app.state.models = queue, db, models
    auth = [Depends(require_token)]

    @app.exception_handler(JobError)
    def job_error(_, e):
        return JSONResponse({"detail": str(e), **explain(e.code)}, STATUS_OF_CODE.get(e.code, 400))

    @app.exception_handler(AnyHTTPException)
    def http_error(_, e):
        code = CODE_OF_STATUS.get(e.status_code)
        return JSONResponse({"detail": e.detail, **(explain(code) if code else {})}, e.status_code)

    @app.exception_handler(Exception)
    def unexpected(request, e):
        log.error("%s %s", request.method, request.scope["route"].path if "route" in request.scope else "?", exc_info=e)
        return JSONResponse({"detail": f"Unexpected error ({type(e).__name__}).", **explain("PROCESSING_FAILED")}, 500)

    def touch(pid):
        db.execute("UPDATE projects SET updated_at=?, version=version+1 WHERE id=?", now(), pid)

    def project_or_404(project_id):
        return found(db.one("SELECT * FROM projects WHERE id=?", project_id), "project")

    def found(row, what):
        if not row:
            raise HTTPException(404, f"This {what} does not exist.")
        return row

    @app.get("/health", dependencies=auth)
    def health():
        return {"ok": True, "version": VERSION, "notice": notice}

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

    @app.get("/storage", dependencies=auth)
    def storage_use():
        """Size of everything the app keeps. Reads many folders, so only when the user asks."""
        store, out = queue.store(), Path(settings_mod.load(db).output_dir or data / "output")
        sizes = {"results": sum(folder_size(p) for p in out.glob("project-*")), "models": folder_size(data / "models"),
                 "temporary": store.used(), "received": folder_size(data / "received"), "previews": folder_size(data / "video") + folder_size(data / "audio") + folder_size(data / "colors"),
                 "backups": folder_size(data / "backups"), "logs": folder_size(data / "logs")}
        return {"folder": str(data), "logs": str(data / "logs"), "mb": {k: round(v / 1e6, 1) for k, v in sizes.items()}}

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

    @app.post("/models/{mid}/pause", dependencies=auth)
    def pause_model(mid: str):
        return model_action(mid, models.pause)

    @app.post("/models/{mid}/verify", dependencies=auth)
    def verify_model(mid: str):
        return model_action(mid, models.verify)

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
        pid = db.execute("INSERT INTO projects (uid, name, notes, created_at, updated_at) VALUES (?,?,?,?,?)",
                         secrets.token_hex(16), body.name.strip(), body.notes, now(), now())
        return project_or_404(pid)

    @app.get("/projects/{pid}", dependencies=auth)
    def get_project(pid: int):
        return {**project_or_404(pid),
                "media": [{**m, "missing": not Path(m["path"]).is_file()} for m in
                          db.all("SELECT * FROM media_files WHERE project_id=? ORDER BY id", pid)],
                "jobs": [queue.get(r["id"]) for r in
                         db.all("SELECT id FROM restoration_jobs WHERE project_id=? ORDER BY id DESC", pid)]}

    @app.put("/projects/{pid}", dependencies=auth)
    def update_project(pid: int, body: ProjectIn):
        project_or_404(pid)
        db.execute("UPDATE projects SET name=?, notes=? WHERE id=?", body.name.strip(), body.notes, pid)
        touch(pid)
        return project_or_404(pid)

    @app.post("/projects/{pid}/duplicate", dependencies=auth, status_code=201)
    def duplicate_project(pid: int):
        p = project_or_404(pid)
        with db.transaction():
            new = db.execute("INSERT INTO projects (uid, name, notes, created_at, updated_at) VALUES (?,?,?,?,?)",
                             secrets.token_hex(16), f"{p['name']} (copy)", p["notes"], now(), now())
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
        timed = db.all("SELECT id FROM media_files WHERE project_id=? AND kind IN ('video','audio')", pid)
        photos = db.all("SELECT path FROM media_files WHERE project_id=? AND kind='photo'", pid)
        db.execute("DELETE FROM projects WHERE id=?", pid)
        for m in photos if queue.colors else ():
            colorize.drop(queue.colors, m["path"])
        for m in timed:  # only small pictures and sound copies the app made for its own use
            shutil.rmtree(data / "video" / f"media-{m['id']}", ignore_errors=True)
            forget(data, m["id"])
        queue.clean_temp()

    @app.post("/projects/{pid}/export", dependencies=auth)
    def export_project(pid: int, body: ExportIn):
        path, text = Path(body.path), portable.dump(db, project_or_404(pid))
        try:
            with open(path, "x", encoding="utf-8") as f:
                f.write(text)
        except FileExistsError:
            raise HTTPException(409, "A file with this name already exists. Choose another name.")
        except OSError as e:
            raise HTTPException(400, f"Cannot write this file: {e}")
        db.execute("INSERT INTO export_records (project_id, path, kind, at) VALUES (?,?,'settings',?)", pid, str(path), now())
        return {"path": str(path)}

    @app.post("/projects/import", dependencies=auth, status_code=201)
    def import_project(body: ImportIn):
        """Reads a project file made on Windows or Android. Photos and videos are not part of the file."""
        return get_project(portable.load(db, body.path, body.as_copy, secrets.token_hex(16)))

    @app.delete("/media/{mid}", dependencies=auth, status_code=204)
    def remove_media(mid: int):
        """Takes a file out of the project. The file itself stays on disk."""
        media = found(db.one("SELECT * FROM media_files WHERE id=?", mid), "file")
        if db.one(f"SELECT 1 FROM restoration_jobs WHERE media_id=? AND status IN {ACTIVE}", mid):
            raise HTTPException(409, "This file has unfinished jobs. Cancel them first.")
        db.execute("DELETE FROM media_files WHERE id=?", mid)
        if media["kind"] in ("video", "audio"):
            shutil.rmtree(data / "video" / f"media-{mid}", ignore_errors=True)
            forget(data, mid)
        elif queue.colors:
            colorize.drop(queue.colors, media["path"])
        touch(media["project_id"])

    @app.post("/media/{mid}/edit/preview", dependencies=auth)
    def edit_preview(mid: int, body: EditParams):
        media = found(db.one("SELECT * FROM media_files WHERE id=? AND kind='photo'", mid), "photo")
        return as_jpeg(edit.preview(media["path"], body.model_dump()))

    def as_jpeg(rgb):
        out = Image.fromarray(rgb)
        buf = io.BytesIO()
        out.save(buf, "JPEG", quality=90)
        return {"jpeg": base64.b64encode(buf.getvalue()).decode(), "width": out.width, "height": out.height}

    def photo_file(mid):
        path = found(db.one("SELECT * FROM media_files WHERE id=? AND kind='photo'", mid), "photo")["path"]
        if not Path(path).is_file():
            raise JobError("The original file was moved or deleted.", "FILE_MISSING")
        return path

    @app.post("/media/{mid}/color/preview", dependencies=auth)
    def color_preview(mid: int, body: ColorizeParams):
        """The photo with these settings. Only after the AI has coloured it once; then it takes a moment."""
        out = colorize.preview(queue.colors, photo_file(mid), body.model_dump())
        if out is None:
            raise HTTPException(409, "Add color once. After that, changes are shown at once.")
        return as_jpeg(out)

    @app.post("/media/{mid}/film/preview", dependencies=auth)
    def film_preview(mid: int, body: FilmParams, marks: bool = False):
        """The film with these settings. The colors of the AI are in it once it has looked at the film."""
        rgb, facts = film.preview(queue.colors, photo_file(mid), body.model_dump(), marks)
        return {**as_jpeg(rgb), **facts}

    @app.get("/media/{mid}/color/versions", dependencies=auth)
    def color_versions(mid: int):
        """The colorings of the AI to choose from, as small pictures. Empty until it looked at the photo."""
        return [{"version": i, **as_jpeg(rgb)} for i, rgb in colorize.versions(queue.colors, photo_file(mid))]

    @app.post("/media/{mid}/tint/preview", dependencies=auth)
    def tint_preview(mid: int, body: TintParams):
        rgb, scale = colorize.small_photo(photo_file(mid))
        p = body.model_dump()
        return as_jpeg(tint.tint(rgb, p["strokes"], p["strength"], scale=scale))

    @app.post("/media/{mid}/tint/suggest", dependencies=auth)
    def suggest_color(mid: int, body: SuggestIn):
        """What the AI, or the photo itself, says about the color of a painted place."""
        path = photo_file(mid)
        rgb, scale = colorize.small_photo(path)
        found = colorize.kept(queue.colors, path)
        light, color = tint.suggest(rgb, body.stroke.model_dump(), scale, None if found is None else colorize.choose(found, None))
        return {"light": round(light, 1), "color": color}

    @app.post("/projects/{pid}/media", dependencies=auth, status_code=201)
    def add_media(pid: int, body: MediaIn):
        project_or_404(pid)
        path = Path(body.path)
        if not path.is_absolute() or not path.is_file():
            raise JobError("This file does not exist.", "FILE_MISSING")
        kind, info, width, height = "photo", None, None, None
        try:
            if body.sound_only:
                raise UnidentifiedImageError
            with Image.open(path) as im:
                width, height = im.size
                if im.getexif().get(0x0112) in (5, 6, 7, 8):  # stored sideways
                    width, height = height, width
        except UnidentifiedImageError:
            kind, info = probe_timed(path, body.sound_only)
            width, height = info.get("width"), info.get("height")
        except (OSError, Image.DecompressionBombError) as e:
            raise HTTPException(415, f"This photo cannot be read: {e}")
        # A result made from a video frame still belongs to that frame.
        origin = db.one("SELECT m.frame_of, m.frame_index FROM restoration_jobs j JOIN media_files m ON m.id=j.media_id "
                        "WHERE j.output_path=? AND m.frame_of IS NOT NULL", str(path)) or {}
        db.execute("INSERT INTO media_files (project_id, path, kind, size_bytes, width, height, added_at, info, "
                   "frame_of, frame_index) VALUES (?,?,?,?,?,?,?,?,?,?) ON CONFLICT(project_id, path) DO UPDATE SET "
                   "size_bytes=excluded.size_bytes, width=excluded.width, height=excluded.height, info=excluded.info, "
                   "kind=excluded.kind WHERE NOT (media_files.kind='video' AND excluded.kind IN ('video','audio'))",
                   pid, str(path), kind, path.stat().st_size, width, height, now(), json.dumps(info) if info else None,
                   origin.get("frame_of"), origin.get("frame_index"))
        touch(pid)
        media = db.one("SELECT * FROM media_files WHERE project_id=? AND path=?", pid, str(path))
        if kind == "video":
            find_scenes(media)
        return media

    @app.post("/media/{mid}/damage", dependencies=auth)
    def suggest_damage(mid: int, body: RepairParams):
        """Automatically found scratches as a small transparent PNG, for the user to check."""
        media = found(db.one("SELECT * FROM media_files WHERE id=?", mid), "photo")
        mask = repair.find_damage(load_image(media["path"]), body.sensitivity)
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
        return faces.detect(load_image(media["path"]))

    facts = SoundFacts(data)
    find_scenes, restore_video = add_video_routes(app, auth, db, queue, data, found, facts)
    restore_sound = add_audio_routes(app, auth, db, queue, facts, found)

    # jobs
    def owner(jid):
        """Who does this job: the queue of this PC or the cloud."""
        return remote.jobs if found(queue.get(jid), "job")["location"] == "CLOUD" else queue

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
        if body.type == "photo_upscale":
            upscale.output_size(media["width"], media["height"], params)
        remembered = {k: v for k, v in params.items() if k not in ("strokes", "faces", "crop", "points")}
        db.execute("INSERT INTO restoration_settings (project_id, job_type, params) VALUES (?,?,?) "
                   "ON CONFLICT(project_id, job_type) DO UPDATE SET params=excluded.params",
                   media["project_id"], body.type, json.dumps(remembered))
        return queue.add(media, body.type, params)

    @app.post("/jobs/{jid}/cancel", dependencies=auth)
    def cancel_job(jid: int):
        if not owner(jid).cancel(jid):
            raise HTTPException(409, "This job has already ended.")
        return queue.get(jid)

    @app.post("/jobs/{jid}/pause", dependencies=auth)
    def pause_job(jid: int):
        if not owner(jid).pause(jid):
            raise HTTPException(409, "Only a running video job can be paused.")
        return queue.get(jid)

    @app.post("/jobs/{jid}/resume", dependencies=auth)
    def resume_job(jid: int):
        if not owner(jid).resume(jid):
            raise HTTPException(409, "This job cannot be resumed now.")
        return queue.get(jid)

    def has_sound(mid):
        return bool(json.loads(db.one("SELECT info FROM media_files WHERE id=?", mid)["info"] or "{}").get("audio"))

    # Device Bridge: what a phone may start, with the same checks as the app on this PC
    def check_remote(job_type, params):
        """The settings with their defaults, and what the engine needs to name its models. Never a folder of this PC."""
        def sound(values):
            """A phone does not know the mains hum of a file, so it may leave that to the PC with -1."""
            find = values.get("hum") == -1
            return {**SoundParams(**{**values, "hum": 0 if find else values.get("hum", 0)}).model_dump(), **({"hum": -1} if find else {})}

        if job_type == "audio_restore":
            clean = {"sound": sound(params)}
            return clean, clean
        if job_type == "video_restore":
            export = {k: v for k, v in dict(params.get("export") or {}).items() if k != "folder"}
            chosen = sound(dict(params.get("sound") or {}))
            clean = {**VideoIn(**{**params, "export": export, "sound": {}}).model_dump(), "sound": chosen}
            return clean, {**clean, "scenes": [{"settings": clean["settings"]}]}
        clean = PARAMS[job_type](**params).model_dump()
        return clean, clean

    def start_remote(job_type, mid, params):
        if (params.get("sound") or {}).get("hum") == -1:
            path = db.one("SELECT path FROM media_files WHERE id=?", mid)["path"]
            wanted = job_type == "audio_restore" or params["export"]["audio"] == "restore"
            hum = facts.get(facts.folder(mid) / "sound.json", path).get("hum") if wanted and has_sound(mid) else None
            params = {**params, "sound": {**params["sound"], "hum": hum or 0}}
        if job_type == "audio_restore":
            return restore_sound(mid, SoundIn(**params))
        if job_type == "video_restore":
            return restore_video(mid, VideoIn(**params))
        return add_job(JobIn(media_id=mid, type=job_type, params=params))

    bridge = Bridge(db, queue, data, actions_from(
        check=check_remote, start=start_remote, remove_media=remove_media,
        create_project=lambda name: create_project(ProjectIn(name=name)),
        add_media=lambda pid, path, sound: add_media(pid, MediaIn(path=path, sound_only=sound))), events.publish, VERSION,
        service=service, **(bridge_at or {}))
    app.state.bridge = bridge
    add_bridge_routes(app, auth, bridge)

    def prepare_cloud(media, job_type, params):
        if TYPES.get(job_type) != ("audio" if job_type == "audio_restore" else media["kind"]):
            raise JobError("The cloud cannot do this work.", "NOT_SUPPORTED")
        if job_type == "video_restore" and db.one("SELECT 1 FROM scene_segments WHERE media_id=? AND (excluded OR settings IS NOT NULL) "
                                                  "UNION SELECT 1 FROM video_frames WHERE media_id=?", media["id"], media["id"]):
            raise JobError("Settings for single scenes and repaired frames are only possible on this PC.", "NOT_SUPPORTED")
        try:
            clean, _ = check_remote(job_type, params)
        except ValidationError as e:
            raise RequestValidationError(e.errors(include_context=False, include_url=False))
        return ({"sound": clean["sound"]}, clean["sound"]) if job_type == "audio_restore" else (clean, clean)

    remote = Cloud(db, queue, data, events.publish)
    app.state.cloud = remote
    add_cloud_routes(app, auth, remote, found, prepare_cloud, lambda facts: bridge.transfers.plan(PlanIn(**facts)))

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
