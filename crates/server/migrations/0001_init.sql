-- Mesic full schema (server core).
-- Later migrations use number ranges per area: 0100+ subsonic, 0200+ admin, 0300+ group/ws.
-- Times are unix seconds unless the column name ends in _ms.

CREATE TABLE users (
    id INTEGER PRIMARY KEY,
    username TEXT NOT NULL UNIQUE COLLATE NOCASE,
    password_hash TEXT NOT NULL,
    role TEXT NOT NULL DEFAULT 'user' CHECK (role IN ('admin', 'user')),
    downloads_enabled INTEGER NOT NULL DEFAULT 1,
    disabled INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL
);

-- One row per app install. download_key = per-device key for encrypted offline files.
CREATE TABLE devices (
    id TEXT PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    platform TEXT NOT NULL DEFAULT '',
    download_key TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    last_seen INTEGER,
    last_checkin INTEGER,
    revoked INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX devices_user ON devices(user_id);

-- App refresh tokens (sha256 of the token), rotated on every use.
CREATE TABLE refresh_tokens (
    token_hash TEXT PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id TEXT REFERENCES devices(id) ON DELETE CASCADE,
    expires_at INTEGER NOT NULL,
    created_at INTEGER NOT NULL
);
CREATE INDEX refresh_tokens_user ON refresh_tokens(user_id);

-- Admin panel cookie sessions (sha256 of the cookie value).
CREATE TABLE sessions (
    token_hash TEXT PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    expires_at INTEGER NOT NULL,
    created_at INTEGER NOT NULL
);

CREATE TABLE artists (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE COLLATE NOCASE,
    cover_id TEXT,
    created_at INTEGER NOT NULL
);

CREATE TABLE albums (
    id INTEGER PRIMARY KEY,
    artist_id INTEGER NOT NULL REFERENCES artists(id) ON DELETE CASCADE,
    title TEXT NOT NULL COLLATE NOCASE,
    year INTEGER,
    genre TEXT,
    cover_id TEXT,
    added_at INTEGER NOT NULL,
    UNIQUE (artist_id, title)
);
CREATE INDEX albums_added ON albums(added_at);

CREATE TABLE tracks (
    id INTEGER PRIMARY KEY,
    path TEXT NOT NULL UNIQUE,
    mtime INTEGER NOT NULL,
    size INTEGER NOT NULL,
    title TEXT NOT NULL,
    artist_id INTEGER NOT NULL REFERENCES artists(id),
    album_id INTEGER NOT NULL REFERENCES albums(id),
    album_artist TEXT,
    track_no INTEGER,
    disc_no INTEGER,
    year INTEGER,
    genre TEXT,
    duration_ms INTEGER NOT NULL DEFAULT 0,
    sample_rate INTEGER,
    channels INTEGER,
    bitrate INTEGER,
    format TEXT,
    gain_db REAL,                          -- ReplayGain track gain, else EBU R128 (-18 LUFS ref)
    gain_checked INTEGER NOT NULL DEFAULT 0, -- 1 once R128 analysis was attempted
    cover_id TEXT,
    lyrics TEXT,                           -- embedded lyrics (LRC or plain)
    added_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);
CREATE INDEX tracks_album ON tracks(album_id, disc_no, track_no);
CREATE INDEX tracks_artist ON tracks(artist_id);
CREATE INDEX tracks_added ON tracks(added_at);
CREATE INDEX tracks_genre ON tracks(genre);

-- Full-text search (trigram = substring match, needs >= 3 chars). rowid = tracks.id.
CREATE VIRTUAL TABLE tracks_fts USING fts5(title, artist, album, lyrics, tokenize = 'trigram');

CREATE TRIGGER tracks_fts_ins AFTER INSERT ON tracks BEGIN
    INSERT INTO tracks_fts(rowid, title, artist, album, lyrics) VALUES (NEW.id, NEW.title,
        (SELECT name FROM artists WHERE id = NEW.artist_id), (SELECT title FROM albums WHERE id = NEW.album_id), NEW.lyrics);
END;
CREATE TRIGGER tracks_fts_upd AFTER UPDATE OF title, artist_id, album_id, lyrics ON tracks BEGIN
    DELETE FROM tracks_fts WHERE rowid = OLD.id;
    INSERT INTO tracks_fts(rowid, title, artist, album, lyrics) VALUES (NEW.id, NEW.title,
        (SELECT name FROM artists WHERE id = NEW.artist_id), (SELECT title FROM albums WHERE id = NEW.album_id), NEW.lyrics);
END;
CREATE TRIGGER tracks_fts_del AFTER DELETE ON tracks BEGIN
    DELETE FROM tracks_fts WHERE rowid = OLD.id;
END;
CREATE TRIGGER artists_fts_upd AFTER UPDATE OF name ON artists BEGIN
    UPDATE tracks_fts SET artist = NEW.name WHERE rowid IN (SELECT id FROM tracks WHERE artist_id = NEW.id);
END;
CREATE TRIGGER albums_fts_upd AFTER UPDATE OF title ON albums BEGIN
    UPDATE tracks_fts SET album = NEW.title WHERE rowid IN (SELECT id FROM tracks WHERE album_id = NEW.id);
END;

CREATE TABLE likes (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    rating INTEGER,                        -- optional 1-5 (smart playlists, subsonic setRating)
    created_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, track_id)
);

CREATE TABLE saved_albums (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    album_id INTEGER NOT NULL REFERENCES albums(id) ON DELETE CASCADE,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, album_id)
);

CREATE TABLE followed_artists (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    artist_id INTEGER NOT NULL REFERENCES artists(id) ON DELETE CASCADE,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, artist_id)
);

CREATE TABLE playlist_folders (
    id INTEGER PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    parent_id INTEGER REFERENCES playlist_folders(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    created_at INTEGER NOT NULL
);

CREATE TABLE playlists (
    id INTEGER PRIMARY KEY,
    owner_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    description TEXT,
    folder_id INTEGER REFERENCES playlist_folders(id) ON DELETE SET NULL,
    collaborative INTEGER NOT NULL DEFAULT 0,
    public INTEGER NOT NULL DEFAULT 0,
    smart_rules TEXT,                      -- JSON rules; NULL = normal playlist
    cover_id TEXT,                         -- custom uploaded cover; NULL = mosaic
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);
CREATE INDEX playlists_owner ON playlists(owner_id);

CREATE TABLE playlist_tracks (
    playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
    position INTEGER NOT NULL,
    track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    added_by INTEGER REFERENCES users(id) ON DELETE SET NULL,
    added_at INTEGER NOT NULL,
    PRIMARY KEY (playlist_id, position)
);
CREATE INDEX playlist_tracks_track ON playlist_tracks(track_id);

CREATE TABLE playlist_collaborators (
    playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    added_at INTEGER NOT NULL,
    PRIMARY KEY (playlist_id, user_id)
);

CREATE TABLE plays (
    id INTEGER PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    played_at INTEGER NOT NULL,
    listened_ms INTEGER NOT NULL DEFAULT 0,
    skipped INTEGER NOT NULL DEFAULT 0,
    device_id TEXT,
    scrobbled INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX plays_user_time ON plays(user_id, played_at);
CREATE INDEX plays_track ON plays(track_id);

-- Built transcodes: DATA_DIR/transcodes/<track_id>/<tier>.m4a
CREATE TABLE transcodes (
    track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    tier TEXT NOT NULL,
    size INTEGER NOT NULL,
    built_at INTEGER NOT NULL,
    PRIMARY KEY (track_id, tier)
);

-- Audio analysis (bliss) feature vectors.
CREATE TABLE analysis (
    track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
    vector BLOB,                           -- NULL when analysis failed
    error TEXT,
    analyzed_at INTEGER NOT NULL
);

-- Generated mixes (daily mix 1-6, discover weekly, radio caches).
CREATE TABLE mixes (
    id INTEGER PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kind TEXT NOT NULL,
    idx INTEGER NOT NULL DEFAULT 0,
    title TEXT NOT NULL,
    track_ids TEXT NOT NULL,               -- JSON array
    created_at INTEGER NOT NULL,
    UNIQUE (user_id, kind, idx)
);

-- Lyrics from sidecar files / LRCLIB. lyrics NULL = looked up, nothing found.
CREATE TABLE lyrics_cache (
    track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
    lyrics TEXT,
    source TEXT NOT NULL,
    fetched_at INTEGER NOT NULL
);

CREATE TABLE share_links (
    token TEXT PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('track', 'album', 'playlist', 'artist')),
    target_id INTEGER NOT NULL,
    created_at INTEGER NOT NULL,
    expires_at INTEGER,
    views INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE group_sessions (
    code TEXT PRIMARY KEY,
    host_user_id INTEGER REFERENCES users(id) ON DELETE SET NULL,
    mode TEXT NOT NULL,
    state_json TEXT NOT NULL,              -- serialized core::GroupState
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    ended_at INTEGER
);

CREATE TABLE playback_state (
    user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    state_json TEXT NOT NULL,              -- serialized core::PlaybackState
    updated_at INTEGER NOT NULL
);

CREATE TABLE settings (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);
INSERT INTO settings(key, value) VALUES
    ('allow_original', 'false'),
    ('lyrics_online', 'true'),
    ('download_checkin_days', '30');

CREATE TABLE scrobble_tokens (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    service TEXT NOT NULL CHECK (service IN ('listenbrainz', 'lastfm')),
    token TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, service)
);

CREATE TABLE recent_searches (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    query TEXT NOT NULL,
    searched_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, query)
);

CREATE TABLE logs (
    id INTEGER PRIMARY KEY,
    at INTEGER NOT NULL,
    level TEXT NOT NULL,
    target TEXT NOT NULL,
    message TEXT NOT NULL
);
CREATE INDEX logs_at ON logs(at);
