-- Recommendations: mix descriptions and a co-listen lookup index.
ALTER TABLE mixes ADD COLUMN description TEXT NOT NULL DEFAULT '';
CREATE INDEX IF NOT EXISTS plays_track_time ON plays(track_id, played_at);
