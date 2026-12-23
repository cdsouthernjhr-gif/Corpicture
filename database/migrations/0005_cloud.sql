-- status: waiting, sending, working, fetching, received and delete (the server must still be told), done, deleted.
ALTER TABLE cloud_jobs ADD COLUMN size_bytes INTEGER;
ALTER TABLE cloud_jobs ADD COLUMN seconds REAL;
ALTER TABLE cloud_jobs ADD COLUMN cost REAL;
ALTER TABLE cloud_jobs ADD COLUMN currency TEXT;
ALTER TABLE cloud_jobs ADD COLUMN deleted_at TEXT;
-- Used on the cloud server only: how long it worked for each device. It stays when jobs and files are deleted.
CREATE TABLE cloud_usage (
    device_id TEXT NOT NULL, month TEXT NOT NULL, jobs INTEGER NOT NULL DEFAULT 0, seconds REAL NOT NULL DEFAULT 0,
    PRIMARY KEY (device_id, month));
