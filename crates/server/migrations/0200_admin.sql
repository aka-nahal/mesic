-- Admin panel: tag edits for files that could not be written (read-only MUSIC_DIR).
-- The edit is applied to tracks/artists/albums directly; this table records it so it can be
-- shown in the panel and re-applied if a later rescan re-reads the unchanged file's tags.
CREATE TABLE tag_overrides (
    track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
    title TEXT NOT NULL,
    artist TEXT NOT NULL,
    album TEXT NOT NULL,
    track_no INTEGER,
    year INTEGER,
    genre TEXT,
    updated_at INTEGER NOT NULL
);
