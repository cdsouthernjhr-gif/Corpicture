-- Used on Windows only: the phones that may use this PC. Only a hash of each token is kept.
-- Android keeps its PCs and the encrypted tokens outside the database.
CREATE TABLE paired_devices (
    id TEXT PRIMARY KEY, name TEXT NOT NULL, token_hash TEXT NOT NULL, paired_at TEXT NOT NULL, last_seen_at TEXT);
-- Work received from a phone. It stays as a record after the phone has the result.
CREATE TABLE bridge_jobs (
    id INTEGER PRIMARY KEY, device_id TEXT NOT NULL, device_name TEXT NOT NULL, job_key TEXT NOT NULL,
    name TEXT NOT NULL, kind TEXT NOT NULL, type TEXT NOT NULL, params TEXT NOT NULL,
    size_bytes INTEGER NOT NULL, received_bytes INTEGER NOT NULL DEFAULT 0, sha256 TEXT NOT NULL, path TEXT,
    status TEXT NOT NULL, project_id INTEGER, media_id INTEGER, job_id INTEGER,
    result_name TEXT, result_bytes INTEGER, result_sha256 TEXT, error TEXT, error_code TEXT,
    created_at TEXT NOT NULL, changed_at TEXT NOT NULL, finished_at TEXT, UNIQUE (device_id, job_key));
-- On Windows the phone that sent the work, on Android the PC that does it. Empty for work on this device alone.
ALTER TABLE restoration_jobs ADD COLUMN device_id TEXT;
