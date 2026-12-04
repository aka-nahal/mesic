-- Library extras, stats and social (0500+).

-- Per-user star rating 1-5 (smart playlists). Subsonic's likes.rating is used as a fallback.
CREATE TABLE track_ratings (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    rating INTEGER NOT NULL CHECK (rating BETWEEN 1 AND 5),
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, track_id)
);

-- Privacy: friend activity is opt-in (and only visible to users who opted in themselves).
CREATE TABLE social_prefs (
    user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    share_activity INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL
);

-- Scrobbles waiting to be sent (or retried) to ListenBrainz / Last.fm.
CREATE TABLE scrobble_queue (
    id INTEGER PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    service TEXT NOT NULL CHECK (service IN ('listenbrainz', 'lastfm')),
    play_id INTEGER REFERENCES plays(id) ON DELETE SET NULL,
    track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    listened_at INTEGER NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    next_try_at INTEGER NOT NULL,
    last_error TEXT,
    created_at INTEGER NOT NULL
);
CREATE INDEX scrobble_queue_due ON scrobble_queue(next_try_at);
CREATE INDEX scrobble_queue_user ON scrobble_queue(user_id);

CREATE INDEX share_links_user ON share_links(user_id);
CREATE INDEX plays_user_track ON plays(user_id, track_id, played_at);

-- Search inside lyrics: lyrics from sidecar files / LRCLIB (lyrics_cache) are indexed too
-- when the file has no embedded lyrics.
DROP TRIGGER tracks_fts_ins;
DROP TRIGGER tracks_fts_upd;
CREATE TRIGGER tracks_fts_ins AFTER INSERT ON tracks BEGIN
    INSERT INTO tracks_fts(rowid, title, artist, album, lyrics) VALUES (NEW.id, NEW.title,
        (SELECT name FROM artists WHERE id = NEW.artist_id), (SELECT title FROM albums WHERE id = NEW.album_id),
        COALESCE(NEW.lyrics, (SELECT lyrics FROM lyrics_cache WHERE track_id = NEW.id)));
END;
CREATE TRIGGER tracks_fts_upd AFTER UPDATE OF title, artist_id, album_id, lyrics ON tracks BEGIN
    DELETE FROM tracks_fts WHERE rowid = OLD.id;
    INSERT INTO tracks_fts(rowid, title, artist, album, lyrics) VALUES (NEW.id, NEW.title,
        (SELECT name FROM artists WHERE id = NEW.artist_id), (SELECT title FROM albums WHERE id = NEW.album_id),
        COALESCE(NEW.lyrics, (SELECT lyrics FROM lyrics_cache WHERE track_id = NEW.id)));
END;
CREATE TRIGGER lyrics_cache_fts_ins AFTER INSERT ON lyrics_cache BEGIN
    UPDATE tracks_fts SET lyrics = NEW.lyrics WHERE rowid = NEW.track_id
        AND (SELECT lyrics FROM tracks WHERE id = NEW.track_id) IS NULL;
END;
CREATE TRIGGER lyrics_cache_fts_upd AFTER UPDATE OF lyrics ON lyrics_cache BEGIN
    UPDATE tracks_fts SET lyrics = NEW.lyrics WHERE rowid = NEW.track_id
        AND (SELECT lyrics FROM tracks WHERE id = NEW.track_id) IS NULL;
END;
UPDATE tracks_fts SET lyrics = (SELECT lc.lyrics FROM lyrics_cache lc WHERE lc.track_id = tracks_fts.rowid)
    WHERE rowid IN (SELECT lc.track_id FROM lyrics_cache lc JOIN tracks t ON t.id = lc.track_id
                    WHERE t.lyrics IS NULL AND lc.lyrics IS NOT NULL);
