"""API routes for scenes, frames and video jobs."""
import json
import shutil
from pathlib import Path

from fastapi import HTTPException
from PIL import Image
from pydantic import BaseModel, Field, field_validator

from ai_engine.audio import restore
from ai_engine.core.clock import now
from ai_engine.core.errors import JobError
from ai_engine.video import media as video
from ai_engine.video import movie, scenes

from ..storage.temp import GB
from .audio_routes import SoundParams


class SceneSettings(BaseModel):
    denoise: int = Field(0, ge=0, le=2)
    deblock: bool = False
    fade: float = Field(0, ge=0, le=1)
    deflicker: bool = False
    stabilize: bool = False
    sharpen: float = Field(0, ge=0, le=1.5)
    brightness: float = Field(0, ge=-1, le=1)
    contrast: float = Field(0, ge=-1, le=1)
    saturation: float = Field(0, ge=-1, le=1)
    warmth: float = Field(0, ge=-1, le=1)
    enhance: bool = False
    colorize: float = Field(0, ge=0, le=1.5)


class ScenesIn(BaseModel):
    ids: list[int] = Field(min_length=1, max_length=20000)
    excluded: bool | None = None
    settings: SceneSettings | None = None
    clear_settings: bool = False


class FrameIn(BaseModel):
    frame: int = Field(ge=0)


class RangeIn(BaseModel):
    start: int = Field(ge=0)
    end: int = Field(ge=1)  # exclusive


class FixIn(RangeIn):
    path: str | None = None  # a repaired picture for one frame; None rebuilds the range from its neighbours


class ExportIn(BaseModel):
    codec: str = Field("h264", pattern="^(h264|h265)$")
    quality: str = Field("high", pattern="^(high|standard|small)$")
    bitrate_kbps: int | None = Field(None, ge=200, le=80000)  # instead of quality
    fps: str | None = Field(None, pattern=r"^(24000/1001|24|25|30000/1001|30|50|60000/1001|60)$")  # None: as the original
    audio: str = Field("keep", pattern="^(keep|none|restore)$")
    folder: str = ""  # empty: the results folder

    @field_validator("folder")
    @classmethod
    def usable(cls, v):
        if v and not (Path(v).is_absolute() and Path(v).is_dir()):
            raise ValueError("must be an existing folder")
        return v


class VideoIn(BaseModel):
    export: ExportIn = ExportIn()
    settings: SceneSettings = SceneSettings()  # for scenes without their own
    height: int | None = Field(None, ge=120, le=2160)
    fps_factor: int = Field(1, ge=1, le=2)
    sound: SoundParams = SoundParams()  # used when export.audio is restore
    only_selected: bool = False  # else scenes that are left out stay in the video unchanged


class PreviewIn(VideoIn):
    frame: int = Field(ge=0)


MAX_REBUILD = 12


def add_video_routes(app, auth, db, queue, data, found, facts):
    root = Path(data) / "video"

    def get_video(mid):
        media = found(db.one("SELECT * FROM media_files WHERE id=? AND kind='video'", mid), "video")
        media["info"] = json.loads(media["info"])
        return media

    def folder(mid):
        path = root / f"media-{int(mid)}"
        path.mkdir(parents=True, exist_ok=True)
        return path

    def guard(action, *args):
        try:
            return action(*args)
        except OSError as e:
            raise JobError(f"The video cannot be read: {e}", "FILE_DAMAGED")

    def find_scenes(media):
        """Queues the search for scenes, unless it was done or is waiting."""
        mid = media["id"]
        if db.one("SELECT 1 FROM scene_segments WHERE media_id=?", mid) or db.one(
                "SELECT 1 FROM restoration_jobs WHERE media_id=? AND type='video_scenes' AND status IN ('queued','running')", mid):
            return
        queue.add(media, "video_scenes", {"info": json.loads(media["info"]), "folder": str(folder(mid))})

    def on_done(job, result):
        if job["type"] == "video_scenes":
            found_ = json.loads(Path(result["output"]).read_text())
            info = {**job["params"]["info"], "frames": found_["frames"], "seek": found_["seek"]}
            with db.transaction():
                db.execute("UPDATE media_files SET info=? WHERE id=?", json.dumps(info), job["media_id"])
                db.execute("DELETE FROM scene_segments WHERE media_id=?", job["media_id"])
                for a, b in zip(found_["bounds"], found_["bounds"][1:]):
                    db.execute("INSERT INTO scene_segments (media_id, start, end) VALUES (?,?,?)", job["media_id"], a, b)
        elif job["type"] == "video_preview":
            side = Path(result["output"]).with_suffix(".json")
            result["stats"]["seconds_per_frame"] = json.loads(side.read_text())["seconds"]
            side.unlink()
        elif job["type"] == "audio_preview":
            result["stats"]["before"] = str(Path(result["output"]).with_name(f"preview-{job['id']}-before.wav"))
            length = job["params"]["info"]["seconds"]
            result["stats"]["start"] = max(0.0, min(job["params"]["start"], length - restore.PREVIEW))

    queue.on_done = on_done

    def rows(mid):
        out = db.all("SELECT * FROM scene_segments WHERE media_id=? ORDER BY start", mid)
        for r in out:
            r["settings"] = json.loads(r["settings"]) if r["settings"] else None
            r["excluded"] = bool(r["excluded"])
        return out

    def fixed(mid):
        return {r["frame_index"]: r["restored_path"] for r in
                db.all("SELECT frame_index, restored_path FROM video_frames WHERE media_id=? ORDER BY frame_index", mid)
                if Path(r["restored_path"]).is_file()}

    @app.get("/media/{mid}/video", dependencies=auth)
    def video_details(mid: int):
        media = get_video(mid)
        return {**media, "scenes": rows(mid), "fixed": list(fixed(mid)),
                "seconds_per_frame": next((j["stats"].get("seconds_per_frame") for j in queue.list()
                                           if j["media_id"] == mid and j["type"] == "video_preview" and j["stats"]), None)}

    @app.post("/media/{mid}/scenes/find", dependencies=auth, status_code=202)
    def search_scenes(mid: int):
        find_scenes(db.one("SELECT * FROM media_files WHERE id=?", get_video(mid)["id"]))
        return {}

    @app.put("/media/{mid}/scenes", dependencies=auth)
    def change_scenes(mid: int, body: ScenesIn):
        get_video(mid)
        with db.transaction():
            for i in body.ids:
                if body.excluded is not None:
                    db.execute("UPDATE scene_segments SET excluded=? WHERE id=? AND media_id=?", body.excluded, i, mid)
                if body.settings or body.clear_settings:
                    value = None if body.clear_settings else body.settings.model_dump_json()
                    db.execute("UPDATE scene_segments SET settings=? WHERE id=? AND media_id=?", value, i, mid)
        return rows(mid)

    @app.post("/media/{mid}/scenes/split", dependencies=auth)
    def split_scene(mid: int, body: FrameIn):
        """Starts a new scene at this frame."""
        get_video(mid)
        s = db.one("SELECT * FROM scene_segments WHERE media_id=? AND start<? AND end>?", mid, body.frame, body.frame)
        if not s:
            raise HTTPException(409, "A scene already starts at this frame.")
        with db.transaction():
            db.execute("UPDATE scene_segments SET end=? WHERE id=?", body.frame, s["id"])
            db.execute("INSERT INTO scene_segments (media_id, start, end, excluded, settings) VALUES (?,?,?,?,?)",
                       mid, body.frame, s["end"], s["excluded"], s["settings"])
        return rows(mid)

    @app.post("/media/{mid}/scenes/{sid}/merge", dependencies=auth)
    def merge_scene(mid: int, sid: int):
        """Joins a scene with the next one; the first scene's settings stay."""
        s = found(db.one("SELECT * FROM scene_segments WHERE id=? AND media_id=?", sid, mid), "scene")
        after = db.one("SELECT * FROM scene_segments WHERE media_id=? AND start=?", mid, s["end"])
        if not after:
            raise HTTPException(409, "This is the last scene.")
        with db.transaction():
            db.execute("DELETE FROM scene_segments WHERE id=?", after["id"])
            db.execute("UPDATE scene_segments SET end=? WHERE id=?", after["end"], sid)
        return rows(mid)

    @app.get("/media/{mid}/thumbs", dependencies=auth)
    def thumbs(mid: int, frames: str):
        """Small pictures of the given frames (comma separated, at most 60)."""
        media = get_video(mid)
        try:
            wanted = sorted({int(f) for f in frames.split(",")})[:60]
        except ValueError:
            raise HTTPException(422, "frames must be numbers")
        last = media["info"]["frames"] - 1
        made = guard(scenes.thumbnails, media["path"], media["info"], folder(mid), [f for f in wanted if 0 <= f <= last])
        fixes = fixed(mid)
        return [{"frame": n, "path": fixes.get(n, p), "fixed": n in fixes} for n, p in made.items()]

    def original(media, n):
        """The unchanged frame as a full-size PNG. Only the newest pictures are kept."""
        if n >= media["info"]["frames"]:
            raise HTTPException(404, "This frame does not exist.")
        frames = folder(media["id"]) / "frames"
        frames.mkdir(exist_ok=True)
        path = frames / f"frame-{n:06d}.png"
        if not path.exists():
            picture = guard(lambda: next(video.read(media["path"], media["info"], n, 1)))
            for old in sorted(frames.glob("*.png"), key=lambda p: p.stat().st_mtime)[:-60]:
                old.unlink(missing_ok=True)
            Image.fromarray(picture).save(path, "PNG", compress_level=1)
        return path

    @app.get("/media/{mid}/frames/{n}", dependencies=auth)
    def frame(mid: int, n: int):
        media = get_video(mid)
        return {"frame": n, "path": str(original(media, n)), "fixed": fixed(mid).get(n)}

    def own_folder(media):
        """Repaired frames are the user's work, so they live with the results, not in a cache."""
        path = queue.output_dir(media["project_id"]) / f"frames-{media['id']}"
        path.mkdir(parents=True, exist_ok=True)
        return path

    @app.post("/media/{mid}/frames/{n}/edit", dependencies=auth, status_code=201)
    def edit_frame(mid: int, n: int):
        """Makes a frame available to all photo tools."""
        media = get_video(mid)
        path = Path(fixed(mid).get(n) or own_folder(media) / f"{Path(media['path']).stem}_frame-{n:06d}.png")
        if not path.exists():
            shutil.copyfile(original(media, n), path)
        with Image.open(path) as im:
            w, h = im.size
        db.execute("INSERT INTO media_files (project_id, path, kind, size_bytes, width, height, added_at, frame_of, frame_index) "
                   "VALUES (?,?,'photo',?,?,?,?,?,?) ON CONFLICT(project_id, path) DO UPDATE SET "
                   "frame_of=excluded.frame_of, frame_index=excluded.frame_index",
                   media["project_id"], str(path), path.stat().st_size, w, h, now(), mid, n)
        return db.one("SELECT * FROM media_files WHERE project_id=? AND path=?", media["project_id"], str(path))

    @app.put("/media/{mid}/frames", dependencies=auth)
    def fix_frames(mid: int, body: FixIn):
        media = get_video(mid)
        if not body.start < body.end <= media["info"]["frames"]:
            raise HTTPException(422, "These frames do not exist.")
        if body.path:
            if body.end - body.start != 1 or not Path(body.path).is_file():
                raise HTTPException(422, "Choose one frame and an existing picture.")
            new = {body.start: body.path}
        else:
            if body.end - body.start > MAX_REBUILD:
                raise HTTPException(422, f"At most {MAX_REBUILD} frames in a row can be rebuilt from their neighbours.")
            new = guard(movie.rebuild, media["path"], media["info"], body.start, body.end, own_folder(media))
        with db.transaction():
            for n, path in new.items():
                db.execute("INSERT INTO video_frames (media_id, frame_index, restored_path) VALUES (?,?,?) "
                           "ON CONFLICT(media_id, frame_index) DO UPDATE SET restored_path=excluded.restored_path", mid, n, path)
        return {"fixed": list(fixed(mid))}

    @app.post("/media/{mid}/frames/reset", dependencies=auth)
    def reset_frames(mid: int, body: RangeIn):
        """Uses the original frames again. The repaired pictures stay on disk."""
        get_video(mid)
        db.execute("DELETE FROM video_frames WHERE media_id=? AND frame_index>=? AND frame_index<?", mid, body.start, body.end)
        return {"fixed": list(fixed(mid))}

    def job_params(media, body):
        all_scenes = rows(media["id"])
        if not all_scenes:
            raise HTTPException(409, "Wait until the scenes have been found.")
        if not Path(media["path"]).is_file():
            raise HTTPException(409, "The original video was moved or deleted.")
        st = Path(media["path"]).stat()
        sound = facts.params(media, body.sound) if body.export.audio == "restore" and media["info"]["audio"] else {}
        return all_scenes, {
            **sound,
            "info": media["info"], "height": body.height, "fps_factor": body.fps_factor,
            "export": body.export.model_dump(),
            "frames": {str(k): v for k, v in fixed(media["id"]).items()}, "stamp": [st.st_size, st.st_mtime_ns],
            "folder": str(folder(media["id"]))}

    def spec(scene, body):
        return {"start": scene["start"], "end": scene["end"],
                "settings": None if scene["excluded"] else scene["settings"] or body.settings.model_dump()}

    @app.post("/media/{mid}/estimate", dependencies=auth)
    def estimate(mid: int, body: VideoIn):
        """Disk space and memory for a restoration, before it starts."""
        _, params = restore_params(mid, body)
        info, temp = params["info"], movie.temp_bytes(params)
        store = queue.store()
        return {"temp_gb": round(temp / GB, 2), "result_gb": round(temp / GB, 2),
                "disk_free_gb": round(store.free() / GB, 1), "temp_limit_gb": round(store.limit / GB, 1),
                "ram_gb": round(movie.ram_bytes(info["width"], info["height"], params) / GB, 1),
                "models": movie.models(params)}

    @app.post("/media/{mid}/restore", dependencies=auth, status_code=201)
    def restore_video(mid: int, body: VideoIn):
        return queue.add(*restore_params(mid, body, True))

    def restore_params(mid, body, start=False):
        media = get_video(mid)
        all_scenes, params = job_params(media, body)
        chosen = [s for s in all_scenes if not (body.only_selected and s["excluded"])]
        if not any(not s["excluded"] for s in chosen):
            raise HTTPException(409, "All scenes are left out. Select at least one scene.")
        params["scenes"] = [spec(s, body) for s in chosen]
        return (media, "video_restore", params) if start else (media, params)

    @app.post("/media/{mid}/preview", dependencies=auth, status_code=201)
    def preview_frame(mid: int, body: PreviewIn):
        media = get_video(mid)
        all_scenes, params = job_params(media, body)
        scene = next((s for s in all_scenes if s["start"] <= body.frame < s["end"]), None)
        if not scene:
            raise HTTPException(404, "This frame does not exist.")
        params |= {"scenes": [spec({**scene, "excluded": False}, body)], "frame": body.frame, "fps_factor": 1}
        return queue.add(media, "video_preview", params)

    return find_scenes, restore_video
