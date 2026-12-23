CREATE TABLE projects (
    id INTEGER PRIMARY KEY, name TEXT NOT NULL, notes TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE TABLE media_files (
    id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
    path TEXT NOT NULL, kind TEXT NOT NULL, size_bytes INTEGER NOT NULL, width INTEGER, height INTEGER,
    added_at TEXT NOT NULL, UNIQUE (project_id, path));
CREATE TABLE restoration_jobs (
    id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
    media_id INTEGER REFERENCES media_files(id) ON DELETE SET NULL, type TEXT NOT NULL, status TEXT NOT NULL,
    progress REAL NOT NULL DEFAULT 0, params TEXT NOT NULL, source_path TEXT NOT NULL, output_path TEXT,
    provider TEXT, note TEXT, error TEXT, stats TEXT,
    created_at TEXT NOT NULL, started_at TEXT, finished_at TEXT);
CREATE TABLE restoration_settings (
    id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
    job_type TEXT NOT NULL, params TEXT NOT NULL, UNIQUE (project_id, job_type));
CREATE TABLE ai_models (
    id TEXT PRIMARY KEY, version TEXT NOT NULL, installed INTEGER NOT NULL, path TEXT, checked_at TEXT NOT NULL);
CREATE TABLE scene_segments (
    id INTEGER PRIMARY KEY, media_id INTEGER NOT NULL REFERENCES media_files(id) ON DELETE CASCADE,
    position INTEGER NOT NULL, start_seconds REAL NOT NULL, end_seconds REAL NOT NULL,
    excluded INTEGER NOT NULL DEFAULT 0, params TEXT);
CREATE TABLE video_frames (
    id INTEGER PRIMARY KEY, media_id INTEGER NOT NULL REFERENCES media_files(id) ON DELETE CASCADE,
    frame_index INTEGER NOT NULL, timestamp_seconds REAL NOT NULL, status TEXT NOT NULL, restored_path TEXT,
    UNIQUE (media_id, frame_index));
CREATE TABLE processing_history (
    id INTEGER PRIMARY KEY, job_id INTEGER, project_id INTEGER, event TEXT NOT NULL, detail TEXT, at TEXT NOT NULL);
CREATE TABLE export_records (
    id INTEGER PRIMARY KEY, project_id INTEGER, path TEXT NOT NULL, kind TEXT NOT NULL, at TEXT NOT NULL);
CREATE TABLE hardware_profiles (
    id INTEGER PRIMARY KEY, report TEXT NOT NULL, inference TEXT NOT NULL, at TEXT NOT NULL);
CREATE TABLE cloud_jobs (
    id INTEGER PRIMARY KEY, job_id INTEGER REFERENCES restoration_jobs(id) ON DELETE CASCADE,
    provider TEXT NOT NULL, remote_id TEXT, status TEXT NOT NULL, consent_at TEXT NOT NULL);
CREATE TABLE application_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE INDEX jobs_by_status ON restoration_jobs(status, id);
