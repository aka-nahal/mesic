-- Visualizer spectrum timelines (binary "MSPC"), built on demand and evicted least-recently-used.
CREATE TABLE track_spectra (
    track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
    version INTEGER NOT NULL,
    source_mtime INTEGER NOT NULL,
    source_size INTEGER NOT NULL,
    data BLOB,                       -- NULL when the build failed
    error TEXT,
    bytes INTEGER NOT NULL DEFAULT 0,
    built_at INTEGER NOT NULL,
    used_at INTEGER NOT NULL
);
CREATE INDEX track_spectra_used ON track_spectra(used_at);
