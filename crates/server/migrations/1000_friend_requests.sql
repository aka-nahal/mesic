-- Friend requests (1000+). Friends used to be everyone who shared their activity; now a
-- friendship starts as a request from `requester_id` to `addressee_id` and exists once it is
-- accepted. One row per pair of users, whichever direction it was asked in. A declined row
-- stays for a while so the same request can't be sent again right away.
CREATE TABLE friendships (
    requester_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    addressee_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    status TEXT NOT NULL CHECK (status IN ('pending', 'accepted', 'declined')),
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (requester_id, addressee_id),
    CHECK (requester_id <> addressee_id)
);
CREATE UNIQUE INDEX friendships_pair ON friendships(min(requester_id, addressee_id), max(requester_id, addressee_id));
CREATE INDEX friendships_addressee ON friendships(addressee_id, status);

-- Existing friendships stay: every two users who both shared their activity saw each other,
-- so they start out as accepted friends.
INSERT INTO friendships(requester_id, addressee_id, status, created_at, updated_at)
SELECT a.user_id, b.user_id, 'accepted', CAST(strftime('%s', 'now') AS INTEGER), CAST(strftime('%s', 'now') AS INTEGER)
FROM social_prefs a JOIN social_prefs b ON a.user_id < b.user_id
WHERE a.share_activity = 1 AND b.share_activity = 1;
