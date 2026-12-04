-- Hardening (0600+).

-- Subsonic app passwords may repeat across users: a UNIQUE index made setting a taken password
-- fail, which told the caller that another account uses it.
DROP INDEX users_subsonic_key;
CREATE INDEX users_subsonic_key ON users(subsonic_key_hash);

-- Access JWTs carry the user's token generation; bumping it (password change, logout, role
-- change) invalidates every access token issued before.
ALTER TABLE users ADD COLUMN token_gen INTEGER NOT NULL DEFAULT 0;

-- Refresh token families: every rotation keeps the family id, and the consumed token is
-- remembered so presenting it again revokes the whole family (token theft detection).
ALTER TABLE refresh_tokens ADD COLUMN family TEXT;
CREATE TABLE refresh_used (
    token_hash TEXT PRIMARY KEY,
    family TEXT NOT NULL,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    expires_at INTEGER NOT NULL
);

-- Audio analysis: transient failures (spawn error, timeout, missing ffmpeg) are retried.
ALTER TABLE analysis ADD COLUMN attempts INTEGER NOT NULL DEFAULT 1;
ALTER TABLE analysis ADD COLUMN transient INTEGER NOT NULL DEFAULT 0;

-- Files without decodable audio (no duration and no tags): not indexed, retried when they change.
CREATE TABLE scan_skipped (
    path TEXT PRIMARY KEY,
    mtime INTEGER NOT NULL,
    size INTEGER NOT NULL
);
