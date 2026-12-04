-- Subsonic API: per-user app password for token auth (t = md5(password + salt) needs the plaintext).
-- subsonic_password: base64(nonce || AES-256-GCM ciphertext), key derived from the JWT secret.
-- subsonic_key_hash: sha256 hex of the same password, for OpenSubsonic `apiKey` lookups.
ALTER TABLE users ADD COLUMN subsonic_password TEXT;
ALTER TABLE users ADD COLUMN subsonic_key_hash TEXT;
CREATE UNIQUE INDEX users_subsonic_key ON users(subsonic_key_hash);
