-- Group play: server-internal session data next to the public GroupState
-- (votes, play history, contributors, bans, deadlines).
ALTER TABLE group_sessions ADD COLUMN extra_json TEXT NOT NULL DEFAULT '{}';
CREATE INDEX group_sessions_open ON group_sessions(ended_at);
