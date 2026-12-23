-- The two dropped tables were never used by version 1.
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
