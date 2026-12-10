-- Playlist details (0900+): descriptions are now part of the JSON API.
--
-- The `description` column has existed since 0001 but only Subsonic clients could set it, with
-- no limits. The API keeps it trimmed, at most 300 characters, and NULL rather than blank;
-- bring existing rows in line so every playlist the API returns follows those rules.
UPDATE playlists SET description = NULLIF(trim(description), '') WHERE description IS NOT NULL;
UPDATE playlists SET description = rtrim(substr(description, 1, 300)) WHERE length(description) > 300;

