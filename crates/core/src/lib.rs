//! Shared types used by the server and the app. This file is the API contract.
use serde::{Deserialize, Serialize};

pub type Id = i64;

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Artist {
    pub id: Id,
    pub name: String,
    pub album_count: i64,
    pub cover_id: Option<String>,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Album {
    pub id: Id,
    pub title: String,
    pub artist_id: Id,
    pub artist: String,
    pub year: Option<i32>,
    pub genre: Option<String>,
    pub track_count: i64,
    pub duration_ms: i64,
    pub cover_id: Option<String>,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Track {
    pub id: Id,
    pub title: String,
    pub artist_id: Id,
    pub artist: String,
    pub album_id: Id,
    pub album: String,
    pub track_no: Option<i32>,
    pub disc_no: Option<i32>,
    pub year: Option<i32>,
    pub genre: Option<String>,
    pub duration_ms: i64,
    pub cover_id: Option<String>,
    /// dB adjustment to reach the reference loudness (ReplayGain or EBU R128).
    pub gain_db: Option<f32>,
    pub liked: bool,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Playlist {
    pub id: Id,
    pub name: String,
    pub owner_id: Id,
    pub owner: String,
    pub track_count: i64,
    pub duration_ms: i64,
    pub collaborative: bool,
    pub smart_rules: Option<serde_json::Value>,
    pub cover_id: Option<String>,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LoginRequest {
    pub username: String,
    pub password: String,
    pub device_name: Option<String>,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TokenPair {
    pub access_token: String,
    pub refresh_token: String,
    pub expires_in: i64,
    pub device_id: Option<String>,
    pub user: User,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RefreshRequest {
    pub refresh_token: String,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct User {
    pub id: Id,
    pub username: String,
    pub role: Role,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Role {
    Admin,
    User,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Hash)]
#[serde(rename_all = "lowercase")]
pub enum Tier {
    Low,
    Normal,
    High,
    Original,
}

impl Tier {
    pub fn kbps(self) -> Option<u32> {
        match self {
            Tier::Low => Some(96),
            Tier::Normal => Some(160),
            Tier::High => Some(256),
            Tier::Original => None,
        }
    }
    pub fn as_str(self) -> &'static str {
        match self {
            Tier::Low => "low",
            Tier::Normal => "normal",
            Tier::High => "high",
            Tier::Original => "original",
        }
    }
}

/// `GET /api/v1/tracks/{id}/stream-url?tier=` → short-lived signed URL.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StreamUrl {
    pub url: String,
    pub expires_at: i64,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SearchResults {
    pub top: Option<SearchHit>,
    pub tracks: Vec<Track>,
    pub artists: Vec<Artist>,
    pub albums: Vec<Album>,
    pub playlists: Vec<Playlist>,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum SearchHit {
    Track(Track),
    Artist(Artist),
    Album(Album),
    Playlist(Playlist),
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HomeSection {
    pub id: String,
    pub title: String,
    pub items: Vec<HomeItem>,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum HomeItem {
    Track(Track),
    Album(Album),
    Playlist(Playlist),
    Artist(Artist),
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ScanStatus {
    pub running: bool,
    pub scanned: u64,
    pub total: u64,
    pub added: u64,
    pub updated: u64,
    pub removed: u64,
    pub last_finished: Option<i64>,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LyricLine {
    pub time_ms: Option<i64>,
    pub text: String,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Lyrics {
    pub synced: bool,
    pub lines: Vec<LyricLine>,
    pub source: String,
}

/// Report of a play, sent when a track ends or is skipped.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlayReport {
    pub track_id: Id,
    pub listened_ms: i64,
    pub skipped: bool,
    pub played_at: i64,
}

// ---------- WebSocket (/api/v1/ws) ----------
// Versioned, typed messages. The server validates every client message
// against the sender's permissions; nothing from a client is trusted.

pub const WS_PROTOCOL_VERSION: u32 = 1;

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum PlayState {
    Playing,
    Paused,
    Stopped,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PlaybackState {
    pub track_id: Option<Id>,
    pub state: PlayState,
    /// Position at `server_time_ms`.
    pub position_ms: i64,
    pub server_time_ms: i64,
    pub queue: Vec<Id>,
    pub device_id: Option<String>,
    pub volume: f32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct DeviceInfo {
    pub id: String,
    pub name: String,
    pub platform: String,
    pub active: bool,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum GroupMode {
    Jam,
    ListenTogether,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Permission {
    HostOnly,
    Everyone,
    Vote,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupPermissions {
    pub add: Permission,
    pub skip: Permission,
    pub reorder: Permission,
    pub play_pause: Permission,
    pub max_queued_per_member: u32,
    pub fair_queue: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupMember {
    pub id: String,
    pub name: String,
    pub user_id: Option<Id>,
    pub is_host: bool,
    pub is_guest: bool,
    pub joined_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct QueueItem {
    pub item_id: String,
    pub track_id: Id,
    pub added_by: String,
    pub added_by_name: String,
    pub votes: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupState {
    pub code: String,
    pub mode: GroupMode,
    pub locked: bool,
    pub members: Vec<GroupMember>,
    pub permissions: GroupPermissions,
    pub now_playing: Option<QueueItem>,
    pub state: PlayState,
    pub position_ms: i64,
    pub server_time_ms: i64,
    pub queue: Vec<QueueItem>,
    pub skip_votes: u32,
}

pub const GROUP_MAX_MEMBERS: usize = 5;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum ClientMsg {
    Hello {
        version: u32,
        device_name: String,
        platform: String,
    },
    /// NTP-style clock probe: client time t0.
    TimeSync {
        t0: i64,
    },
    // Connect
    UpdatePlayback {
        state: PlaybackState,
    },
    Command {
        target_device: String,
        command: RemoteCommand,
    },
    Transfer {
        target_device: String,
    },
    // Group play
    GroupJoin {
        code: String,
    },
    GroupLeave,
    GroupAdd {
        track_id: Id,
    },
    GroupRemove {
        item_id: String,
    },
    GroupMove {
        item_id: String,
        to_index: usize,
    },
    GroupUpvote {
        item_id: String,
    },
    GroupVoteSkip,
    GroupPlay,
    GroupPause,
    GroupSeek {
        position_ms: i64,
    },
    GroupNext,
    GroupReact {
        emoji: String,
    },
    GroupChat {
        text: String,
    },
    GroupKick {
        member_id: String,
    },
    GroupLock {
        locked: bool,
    },
    GroupSetPermissions {
        permissions: GroupPermissions,
    },
    GroupPassHost {
        member_id: String,
    },
    GroupEnd,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum RemoteCommand {
    Play {
        track_id: Option<Id>,
        position_ms: Option<i64>,
    },
    Pause,
    Next,
    Previous,
    Seek {
        position_ms: i64,
    },
    Volume {
        volume: f32,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum ServerMsg {
    Welcome {
        version: u32,
        device_id: String,
        server_time_ms: i64,
    },
    /// Clock probe reply: t0 echoed, t1 = server time.
    TimeSync {
        t0: i64,
        t1: i64,
    },
    Devices {
        devices: Vec<DeviceInfo>,
    },
    Playback {
        state: PlaybackState,
    },
    Command {
        from_device: String,
        command: RemoteCommand,
    },
    Group {
        state: GroupState,
    },
    /// Start `track_id` at `position_ms` when the server clock reads `at_server_ms`.
    GroupScheduled {
        track_id: Id,
        position_ms: i64,
        at_server_ms: i64,
    },
    GroupReaction {
        member_id: String,
        emoji: String,
    },
    GroupChat {
        member_id: String,
        name: String,
        text: String,
        at: i64,
    },
    GroupEnded {
        reason: String,
    },
    Error {
        code: String,
        message: String,
    },
}

// ---------- Request/response bodies added by the server core ----------

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ArtistDetail {
    pub artist: Artist,
    pub albums: Vec<Album>,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AlbumDetail {
    pub album: Album,
    pub tracks: Vec<Track>,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlaylistDetail {
    pub playlist: Playlist,
    pub tracks: Vec<Track>,
}

/// `POST /api/v1/playlists`.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct CreatePlaylist {
    pub name: String,
    #[serde(default)]
    pub collaborative: bool,
    #[serde(default)]
    pub smart_rules: Option<serde_json::Value>,
    #[serde(default)]
    pub folder_id: Option<Id>,
}

/// `PATCH /api/v1/playlists/{id}`: only provided fields change.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct UpdatePlaylist {
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub collaborative: Option<bool>,
    #[serde(default)]
    pub smart_rules: Option<serde_json::Value>,
    #[serde(default)]
    pub folder_id: Option<Id>,
}

/// `POST /api/v1/playlists/{id}/tracks`: append (or insert at `position`).
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AddTracks {
    pub track_ids: Vec<Id>,
    #[serde(default)]
    pub position: Option<usize>,
}

/// `DELETE /api/v1/playlists/{id}/tracks`: remove entries by 0-based position.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RemoveTracks {
    pub positions: Vec<usize>,
}

/// `POST /api/v1/playlists/{id}/reorder`: move the entry at `from` to `to` (0-based).
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ReorderTrack {
    pub from: usize,
    pub to: usize,
}

/// `POST /api/v1/playlists/{id}/collaborators`.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AddCollaborator {
    pub username: String,
}

/// `POST /api/v1/devices/checkin` → the calling device's download key and whether downloads may play.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceCheckin {
    pub device_id: String,
    pub download_key: String,
    pub downloads_allowed: bool,
    pub checkin_interval_days: i64,
    pub server_time: i64,
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn ws_messages_round_trip() {
        let m: ClientMsg = serde_json::from_str(r#"{"type":"group_add","track_id":7}"#).unwrap();
        assert!(matches!(m, ClientMsg::GroupAdd { track_id: 7 }));
        let s = serde_json::to_string(&ServerMsg::TimeSync { t0: 1, t1: 2 }).unwrap();
        assert_eq!(s, r#"{"type":"time_sync","t0":1,"t1":2}"#);
    }
}
