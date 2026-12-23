"""SQLite storage. One connection, shared behind a lock."""
import json
import sqlite3
import threading
from datetime import datetime, timezone

SCHEMA = """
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
"""

# Version 2: video. The two dropped tables were never used by version 1.
SCHEMA_2 = """
DROP TABLE scene_segments;
DROP TABLE video_frames;
CREATE TABLE scene_segments (
    id INTEGER PRIMARY KEY, media_id INTEGER NOT NULL REFERENCES media_files(id) ON DELETE CASCADE,
    start INTEGER NOT NULL, end INTEGER NOT NULL, excluded INTEGER NOT NULL DEFAULT 0, settings TEXT);
CREATE TABLE video_frames (
    id INTEGER PRIMARY KEY, media_id INTEGER NOT NULL REFERENCES media_files(id) ON DELETE CASCADE,
    frame_index INTEGER NOT NULL, restored_path TEXT NOT NULL, UNIQUE (media_id, frame_index));
ALTER TABLE media_files ADD COLUMN info TEXT;
ALTER TABLE media_files ADD COLUMN frame_of INTEGER REFERENCES media_files(id) ON DELETE SET NULL;
ALTER TABLE media_files ADD COLUMN frame_index INTEGER;
"""
VERSIONS = [SCHEMA, SCHEMA_2]


def now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


class Database:
    def __init__(self, path):
        self._lock = threading.RLock()
        self._con = sqlite3.connect(path, check_same_thread=False, isolation_level=None)
        self._con.row_factory = sqlite3.Row
        self._con.execute("PRAGMA journal_mode=WAL")
        self._con.execute("PRAGMA foreign_keys=ON")
        version = self._con.execute("PRAGMA user_version").fetchone()[0]
        if version > len(VERSIONS):
            raise RuntimeError(f"{path} was made by a newer version of RestoreAI Studio")
        for n, script in enumerate(VERSIONS[version:], version + 1):
            self._con.executescript(f"BEGIN;{script};PRAGMA user_version={n};COMMIT;")

    def execute(self, sql, *args):
        """Runs one statement; returns the new row id for an INSERT."""
        with self._lock:
            return self._con.execute(sql, args).lastrowid

    def all(self, sql, *args):
        with self._lock:
            return [dict(r) for r in self._con.execute(sql, args)]

    def one(self, sql, *args):
        rows = self.all(sql, *args)
        return rows[0] if rows else None

    def transaction(self):
        return _Transaction(self._con, self._lock)

    def setting(self, key, default=None):
        row = self.one("SELECT value FROM application_settings WHERE key=?", key)
        return json.loads(row["value"]) if row else default

    def set_setting(self, key, value):
        self.execute("INSERT INTO application_settings VALUES (?,?) "
                     "ON CONFLICT(key) DO UPDATE SET value=excluded.value", key, json.dumps(value))

    def log(self, event, job_id=None, project_id=None, detail=None):
        self.execute("INSERT INTO processing_history (job_id, project_id, event, detail, at) VALUES (?,?,?,?,?)",
                     job_id, project_id, event, detail, now())

    def close(self):
        with self._lock:
            self._con.close()


class _Transaction:
    def __init__(self, con, lock):
        self.con, self.lock = con, lock

    def __enter__(self):
        self.lock.acquire()
        self.con.execute("BEGIN")

    def __exit__(self, kind, *_):
        try:
            self.con.execute("ROLLBACK" if kind else "COMMIT")
        finally:
            self.lock.release()
