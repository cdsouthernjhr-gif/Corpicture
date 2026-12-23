"""Project files that Windows and Android both read and write. See database/schemas/project.schema.json."""
import json
from pathlib import Path, PureWindowsPath

from pydantic import BaseModel, Field, ValidationError

from ai_engine.core.clock import now
from ai_engine.core.errors import JobError

FORMAT, VERSION = "restoreai-project", 1
MAX_BYTES = 20 * 1024**2


class Project(BaseModel):
    uid: str = Field(pattern="^[0-9a-f]{32}$")
    name: str = Field(min_length=1, max_length=200)
    notes: str = Field("", max_length=20000)
    version: int = Field(1, ge=1)
    created_at: str = Field(max_length=40)
    updated_at: str = Field(max_length=40)


class Media(BaseModel):
    name: str = Field(min_length=1, max_length=500)
    path: str = Field(max_length=4000)  # on the device that wrote the file
    kind: str = Field(pattern="^(photo|video|audio)$")
    size_bytes: int = Field(ge=0)
    width: int | None = None
    height: int | None = None
    info: dict | None = None


class Job(BaseModel):
    media: int | None = None  # position in the media list
    type: str = Field(max_length=60)
    status: str = Field(pattern="^(done|failed|cancelled)$")
    location: str = Field(pattern="^(LOCAL_ANDROID|LOCAL_WINDOWS|CLOUD)$")
    params: dict = {}
    source_path: str = ""
    output_path: str | None = None
    created_at: str = Field(max_length=40)
    finished_at: str | None = None


class Setting(BaseModel):
    job_type: str = Field(max_length=60)
    params: dict


class ProjectFile(BaseModel):
    format: str = Field(pattern=f"^{FORMAT}$")
    format_version: int = Field(ge=1)
    written_by: str = Field("", max_length=40)
    project: Project
    media: list[Media] = Field([], max_length=20000)
    settings: list[Setting] = Field([], max_length=200)
    jobs: list[Job] = Field([], max_length=20000)


def file_name(path):
    return PureWindowsPath(path).name  # understands both / and \


def dump(db, project):
    media = db.all("SELECT * FROM media_files WHERE project_id=? ORDER BY id", project["id"])
    place = {m["id"]: i for i, m in enumerate(media)}
    jobs = db.all("SELECT * FROM restoration_jobs WHERE project_id=? AND status IN ('done','failed','cancelled') "
                  "AND type NOT IN ('video_scenes','video_preview') ORDER BY id", project["id"])
    out = ProjectFile(
        format=FORMAT, format_version=VERSION, written_by="windows",
        project={k: project[k] for k in Project.model_fields},
        media=[{**m, "name": file_name(m["path"]), "info": json.loads(m["info"]) if m["info"] else None} for m in media],
        settings=[{"job_type": s["job_type"], "params": json.loads(s["params"])} for s in
                  db.all("SELECT job_type, params FROM restoration_settings WHERE project_id=?", project["id"])],
        jobs=[{**j, "media": place.get(j["media_id"]), "params": json.loads(j["params"])} for j in jobs])
    return out.model_dump_json(indent=2)


def load(db, path, as_copy, new_uid):
    """Adds the project of a file. An existing project is never changed: the user can import a copy instead."""
    path = Path(path)
    if not path.is_file():
        raise JobError("This file does not exist.", "FILE_MISSING")
    if path.stat().st_size > MAX_BYTES:
        raise JobError("This file is too large for a project file.", "PROJECT_INVALID")
    try:
        f = ProjectFile.model_validate_json(path.read_bytes())
    except (ValidationError, ValueError) as e:
        raise JobError("This is not a RestoreAI project file, or it is damaged.", "PROJECT_INVALID") from e
    if f.format_version > VERSION:
        raise JobError("This project was made by a newer version of RestoreAI Studio.", "PROJECT_INVALID")
    uid, name = f.project.uid, f.project.name
    if db.one("SELECT 1 FROM projects WHERE uid=?", uid):
        if not as_copy:
            raise JobError(f'The project "{name}" is already on this device.', "PROJECT_CONFLICT")
        uid, name = new_uid, f"{name} (imported)"
    with db.transaction():
        pid = db.execute("INSERT INTO projects (uid, version, name, notes, created_at, updated_at) VALUES (?,?,?,?,?,?)",
                         uid, f.project.version, name, f.project.notes, f.project.created_at, now())
        ids, used = [], set()
        for m in f.media:
            here = m.path  # kept as written: it may be a path of another system
            if not Path(here).is_file():
                # Files copied next to the project file are found again by name and size.
                near = path.parent / file_name(m.name)
                here = str(near) if near.is_file() and near.stat().st_size == m.size_bytes else here
            if here in used:
                ids.append(None)
                continue
            used.add(here)
            ids.append(db.execute(
                "INSERT INTO media_files (project_id, path, kind, size_bytes, width, height, added_at, info) "
                "VALUES (?,?,?,?,?,?,?,?)", pid, here, m.kind, m.size_bytes, m.width, m.height, now(),
                json.dumps(m.info) if m.info else None))
        for s in f.settings:
            db.execute("INSERT OR REPLACE INTO restoration_settings (project_id, job_type, params) VALUES (?,?,?)",
                       pid, s.job_type, json.dumps(s.params))
        for j in f.jobs:
            mid = ids[j.media] if j.media is not None and 0 <= j.media < len(ids) else None
            db.execute("INSERT INTO restoration_jobs (project_id, media_id, type, status, progress, params, source_path, "
                       "output_path, location, created_at, finished_at, note) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
                       pid, mid, j.type, j.status, float(j.status == "done"), json.dumps(j.params), j.source_path,
                       j.output_path, j.location, j.created_at, j.finished_at, f"Made on {f.written_by or 'another device'}.")
    return pid
