"""API routes for sound: facts, listening, previews and restoring."""
import json
import shutil
import threading
from pathlib import Path

from fastapi import HTTPException
from pydantic import BaseModel, Field, field_validator

from ai_engine.audio import media as audio
from ai_engine.core.errors import JobError

PLAYABLE = {".wav": "pcm_s16le", ".mp3": "mp3", ".m4a": "aac", ".flac": "flac"}  # what every Windows 10 plays


class SoundParams(BaseModel):
    noise: str = Field("speech", pattern="^(off|gentle|speech)$")  # speech: AI for voices; gentle: for music too
    strength: float = Field(0.6, ge=0, le=1)
    hiss: float = Field(0, ge=0, le=1)
    hum: int = Field(0, json_schema_extra={"enum": [0, 50, 60]})
    clicks: bool = False
    clarity: float = Field(0, ge=0, le=1)
    normalize: bool = True
    volume: float = Field(0, ge=-20, le=20)  # dB
    format: str = Field("wav", pattern="^(wav|flac|mp3|m4a)$")
    quality: str = Field("high", pattern="^(high|standard|small)$")

    @field_validator("hum")
    @classmethod
    def mains(cls, v):
        if v not in (0, 50, 60):
            raise ValueError("must be 0, 50 or 60")
        return v


class SoundIn(BaseModel):
    sound: SoundParams = SoundParams()
    folder: str = ""

    @field_validator("folder")
    @classmethod
    def usable(cls, v):
        if v and not (Path(v).is_absolute() and Path(v).is_dir()):
            raise ValueError("must be an existing folder")
        return v


class SoundPreviewIn(SoundIn):
    start: float = Field(0, ge=0)


def stamp(path):
    st = Path(path).stat()
    return [st.st_size, st.st_mtime_ns]


class SoundFacts:
    """Facts and waveforms, kept in files because measuring a long recording takes a while."""

    def __init__(self, data):
        self.root, self.locks, self.lock = Path(data) / "audio", {}, threading.Lock()

    def folder(self, mid):
        path = self.root / f"media-{int(mid)}"
        path.mkdir(parents=True, exist_ok=True)
        return path

    def cached(self, file, source):
        try:
            old = json.loads(file.read_text())
            return old if old["stamp"] == stamp(source) else None
        except (OSError, ValueError, KeyError):
            return None

    def get(self, file, source, analyse=True):
        with self.lock:
            lock = self.locks.setdefault(str(file), threading.Lock())
        with lock:  # a second request waits for the first instead of measuring again
            found = self.cached(file, source)
            if not found:
                info = audio.probe(source)
                if info["seconds"] > audio.MAX_SECONDS:
                    raise JobError("This recording is longer than 12 hours. Split it first.", "UNSUPPORTED_FILE")
                found = {"stamp": stamp(source), "info": info, **audio.overview(source, info, analyse=analyse)}
                part = file.with_suffix(".part")
                part.write_text(json.dumps(found))
                part.replace(file)
            return found

    def playable(self, copy, source):
        """The file itself, or a 16-bit copy without loss, so that it stays in step with the other sound."""
        info, mark = audio.probe(source), copy.with_suffix(".mark")
        if info["audio"] == PLAYABLE.get(Path(source).suffix.lower()):
            return source
        with self.lock:
            lock = self.locks.setdefault(str(copy), threading.Lock())
        with lock:
            if not copy.is_file() or not self.cached(mark, source):
                if shutil.disk_usage(self.root).free < info["seconds"] * 200_000 + 500 * 1024**2:
                    raise JobError("There is not enough disk space for a copy to listen to.", "INSUFFICIENT_STORAGE")
                part = copy.with_suffix(".part")
                audio.run_ffmpeg(["-i", source, "-map", "0:a:0", "-af", "aresample=async=1:first_pts=0", "-ac",
                                  min(2, info["channels"]), "-ar", 48000, "-c:a", "flac", "-sample_fmt", "s16", "-f", "flac", part])
                part.replace(copy)
                mark.write_text(json.dumps({"stamp": stamp(source)}))
        return copy

    def params(self, media, sound):
        """The settings of a job. Hum is removed only where it was found, if it was measured."""
        known = self.cached(self.folder(media["id"]) / "sound.json", media["path"]) or {}
        lines = known.get("hum_lines") if known.get("hum") == sound.hum else None
        return {"sound": {**sound.model_dump(), "hum_lines": lines or None}, "sound_info":
                {**(known.get("info") or audio.probe(media["path"])), "lufs": known.get("lufs")}}


def add_audio_routes(app, auth, db, queue, facts, found):
    def get_media(mid):
        media = found(db.one("SELECT * FROM media_files WHERE id=? AND kind IN ('audio','video')", mid), "recording")
        if not Path(media["path"]).is_file():
            raise JobError("The original file was moved or deleted.", "FILE_MISSING")
        return media

    def result_of(jid):
        job = found(queue.get(jid), "job")
        if not job["type"].startswith("audio_") or not job["output_path"] or not Path(job["output_path"]).is_file():
            raise HTTPException(404, "This job has no sound.")
        return job

    @app.get("/media/{mid}/sound", dependencies=auth)
    def sound_details(mid: int):
        """Length, format, waveform, loudness and hum. The first call reads the whole recording."""
        media = get_media(mid)
        return {**media, **facts.get(facts.folder(mid) / "sound.json", media["path"])}

    @app.get("/jobs/{jid}/waveform", dependencies=auth)
    def waveform(jid: int, before: bool = False):
        job = result_of(jid)
        path = (job["stats"] or {}).get("before") if before else job["output_path"]
        if not path:
            raise HTTPException(404, "This job has no such sound.")
        return facts.get(facts.folder(job["media_id"] or 0) / f"job-{jid}{'-before' if before else ''}.json", path, analyse=False)

    @app.post("/media/{mid}/listen", dependencies=auth)
    def listen(mid: int):
        """A file Windows can play: the original, or a copy when it has another format."""
        return {"path": str(facts.playable(facts.folder(mid) / "listen.flac", get_media(mid)["path"]))}

    @app.post("/jobs/{jid}/listen", dependencies=auth)
    def listen_to_result(jid: int):
        job = result_of(jid)
        return {"path": str(facts.playable(facts.folder(job["media_id"] or 0) / f"job-{jid}.flac", job["output_path"]))}

    def job(mid, body):
        media = get_media(mid)
        p = facts.params(media, body.sound)
        return media, {"info": p["sound_info"], "sound": p["sound"], "stamp": stamp(media["path"])}

    @app.post("/media/{mid}/sound/preview", dependencies=auth, status_code=201)
    def preview_sound(mid: int, body: SoundPreviewIn):
        media, params = job(mid, body)
        return queue.add(media, "audio_preview", {**params, "start": body.start, "folder": str(facts.folder(mid))})

    @app.post("/media/{mid}/sound/restore", dependencies=auth, status_code=201)
    def restore_sound(mid: int, body: SoundIn):
        media, params = job(mid, body)
        db.execute("INSERT INTO restoration_settings (project_id, job_type, params) VALUES (?,'audio_restore',?) "
                   "ON CONFLICT(project_id, job_type) DO UPDATE SET params=excluded.params",
                   media["project_id"], body.sound.model_dump_json())
        return queue.add(media, "audio_restore", {**params, "export": {"folder": body.folder}})

    return restore_sound


def forget(data, mid):
    """Deletes what the app made for its own use."""
    shutil.rmtree(Path(data) / "audio" / f"media-{int(mid)}", ignore_errors=True)
