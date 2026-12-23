-- uid: the same on every device. version: goes up with every change, to notice conflicts.
ALTER TABLE projects ADD COLUMN uid TEXT NOT NULL DEFAULT '';
ALTER TABLE projects ADD COLUMN version INTEGER NOT NULL DEFAULT 1;
UPDATE projects SET uid = lower(hex(randomblob(16)));
CREATE UNIQUE INDEX projects_uid ON projects(uid);
ALTER TABLE restoration_jobs ADD COLUMN location TEXT NOT NULL DEFAULT 'LOCAL_WINDOWS';
ALTER TABLE restoration_jobs ADD COLUMN error_code TEXT;
