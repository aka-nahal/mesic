-- Browser web player (0800+).

-- Cookie sessions now come in two kinds: 'admin' (the /admin panel, cookie mesic_session) and
-- 'player' (the web player at /, cookie mesic_player). Each cookie is only looked up with its
-- own kind, so a player session can never open the admin panel and vice versa.
ALTER TABLE sessions ADD COLUMN kind TEXT NOT NULL DEFAULT 'admin';
