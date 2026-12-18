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
    /// Optional free text shown under the title (at most 300 characters).
    #[serde(default)]
    pub description: Option<String>,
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
///
/// The optional fields describe what the URL serves; older servers leave them out.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct StreamUrl {
    pub url: String,
    pub expires_at: i64,
    /// The tier the URL serves.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tier: Option<Tier>,
    /// Codec of the served audio: "AAC" for transcoded tiers, the source codec ("FLAC",
    /// "MP3", "ALAC", ...) for `original`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub codec: Option<String>,
    /// Bitrate in kbps (nominal for transcodes, the source's average for originals).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bitrate_kbps: Option<u32>,
    /// Sample rate in Hz, when known.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sample_rate: Option<u32>,
    /// True when the audio is lossless (only possible for `original`).
    #[serde(default)]
    pub lossless: bool,
}

/// `GET /api/v1/me`: the signed-in user plus what this server lets them do.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Me {
    #[serde(flatten)]
    pub user: User,
    /// Whether `tier=original` streams are allowed (admin setting). Absent on older servers.
    #[serde(default)]
    pub allow_original: bool,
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
    Mix(Mix),
}

/// A generated mix ("Daily Mix 1-6", "Discover Weekly"). Stable for the day (week for Discover Weekly).
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Mix {
    /// "daily-1".."daily-6" or "discover-weekly".
    pub id: String,
    pub title: String,
    pub description: String,
    pub tracks: Vec<Track>,
    /// Up to 4 distinct album covers (for a mosaic).
    pub cover_ids: Vec<String>,
    /// Unix time the mix was generated.
    pub generated_at: i64,
}

/// A track in a smart-shuffled playlist; `recommended` marks songs mixed in from outside the playlist.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ShuffleItem {
    #[serde(flatten)]
    pub track: Track,
    pub recommended: bool,
}

/// Progress of the background audio analysis job (admin panel).
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct AnalysisStatus {
    /// True while a track is being analysed.
    pub running: bool,
    pub paused: bool,
    /// Tracks with a feature vector.
    pub analyzed: u64,
    /// Tracks in the library.
    pub total: u64,
    /// Tracks the analyser could not read (not retried until the file changes).
    pub failed: u64,
    pub workers: u32,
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

/// A song on LRCLIB that is probably the one asked about (its name is close, not exact):
/// offered to the user, who confirms it before its lyrics are kept for the track.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct LyricsMatch {
    /// LRCLIB's id of the record.
    pub lrclib_id: i64,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_ms: Option<i64>,
    pub synced: bool,
    /// The first few lines, without timestamps.
    pub preview: Vec<String>,
    /// How close the match is, 0..1.
    pub score: f32,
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

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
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

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct DeviceInfo {
    pub id: String,
    pub name: String,
    pub platform: String,
    pub active: bool,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum GroupMode {
    Jam,
    ListenTogether,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Permission {
    HostOnly,
    Everyone,
    Vote,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupPermissions {
    pub add: Permission,
    pub skip: Permission,
    pub reorder: Permission,
    pub play_pause: Permission,
    /// 0 = unlimited. The host is exempt.
    pub max_queued_per_member: u32,
    pub fair_queue: bool,
    /// Guests may only add, upvote, vote, react and chat unless this is true.
    #[serde(default)]
    pub guests_can_control: bool,
}

/// Ready-made permission sets offered when creating a session.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "snake_case")]
pub enum PermissionPreset {
    /// Everyone can do everything, no queue limit.
    Party,
    /// Everyone adds; skip, reorder and play/pause go to a vote (> half of members).
    #[default]
    Democratic,
    /// Everyone adds; only the host skips, reorders and plays/pauses.
    HostControls,
}

impl GroupPermissions {
    pub fn preset(p: PermissionPreset) -> Self {
        use Permission::*;
        let (skip, reorder, play_pause, max, guests) = match p {
            PermissionPreset::Party => (Everyone, Everyone, Everyone, 0, true),
            PermissionPreset::Democratic => (Vote, Vote, Vote, 10, false),
            PermissionPreset::HostControls => (HostOnly, HostOnly, HostOnly, 5, false),
        };
        GroupPermissions {
            add: Everyone,
            skip,
            reorder,
            play_pause,
            max_queued_per_member: max,
            fair_queue: true,
            guests_can_control: guests,
        }
    }
}

impl Default for GroupPermissions {
    fn default() -> Self {
        GroupPermissions::preset(PermissionPreset::default())
    }
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupMember {
    pub id: String,
    pub name: String,
    pub user_id: Option<Id>,
    pub is_host: bool,
    pub is_guest: bool,
    pub joined_at: i64,
    /// False while the member is disconnected (within the reconnect grace period).
    #[serde(default)]
    pub connected: bool,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct QueueItem {
    pub item_id: String,
    pub track_id: Id,
    pub added_by: String,
    pub added_by_name: String,
    pub votes: u32,
    /// 0 when unknown.
    #[serde(default)]
    pub duration_ms: i64,
}

/// Server-authoritative session state. While `state == Playing` the position at server
/// time `t` is `position_ms + max(0, t - server_time_ms)` (see [`GroupState::position_at`]);
/// `server_time_ms` may lie up to ~500 ms in the future for a scheduled start.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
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

impl GroupState {
    /// Expected playback position of the current track at server time `server_now_ms`.
    pub fn position_at(&self, server_now_ms: i64) -> i64 {
        sync::expected_position(
            self.state,
            self.position_ms,
            self.server_time_ms,
            server_now_ms,
        )
    }
}

impl PlaybackState {
    /// Expected position of this playback at server time `server_now_ms`.
    pub fn position_at(&self, server_now_ms: i64) -> i64 {
        sync::expected_position(
            self.state,
            self.position_ms,
            self.server_time_ms,
            server_now_ms,
        )
    }
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupContributor {
    pub member_id: String,
    pub name: String,
    pub tracks_added: u32,
}

/// Summary sent when a session ends (also `GET /api/v1/group/{code}/recap`).
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupRecap {
    pub code: String,
    /// Track ids in the order they were played.
    pub tracks_played: Vec<Id>,
    /// Most tracks added first.
    pub contributors: Vec<GroupContributor>,
    pub started_at: i64,
    pub ended_at: i64,
}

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
    /// The current item finished playing on the client (only needed when its duration is unknown).
    GroupTrackEnded {
        item_id: String,
    },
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
    /// Sent to a connection after it joined/attached: its own member id.
    GroupJoined {
        member_id: String,
    },
    /// A vote is open (skip votes are also in `GroupState::skip_votes`).
    GroupVote {
        action: String,
        votes: u32,
        needed: u32,
    },
    /// Sent right before `GroupEnded`.
    GroupRecap {
        recap: GroupRecap,
    },
    Error {
        code: String,
        message: String,
    },
    /// Friend requests and friendships of this user changed: `event` is `request` (`user_id`
    /// asked to be friends), `accepted` (`user_id` accepted) or `changed` (a request or
    /// friendship with `user_id` went away or was answered elsewhere). Clients refresh their lists.
    FriendUpdate {
        event: String,
        user_id: Id,
        username: String,
    },
}

/// Client-side clock sync and drift correction (pure functions shared by the app and tests).
pub mod sync {
    use crate::PlayState;

    /// Probes kept for an offset estimate (the lowest-RTT ones).
    pub const PROBES_USED: usize = 5;
    /// Drift below this is ignored.
    pub const DEADBAND_MS: i64 = 40;
    /// Drift above this is corrected with a seek instead of a rate nudge.
    pub const SEEK_THRESHOLD_MS: i64 = 500;
    pub const RATE_MIN: f64 = 0.97;
    pub const RATE_MAX: f64 = 1.03;
    /// How often clients run [`correction`].
    pub const CORRECTION_INTERVAL_MS: i64 = 2000;
    /// How often clients re-run clock sync.
    pub const RESYNC_INTERVAL_MS: i64 = 30_000;
    /// How far in the future the server schedules starts.
    pub const SCHEDULE_LEAD_MS: i64 = 500;

    /// One NTP-style probe: `t0` client send, `t1` server time (`ServerMsg::TimeSync`), `t2` client receive.
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub struct ClockSample {
        pub t0: i64,
        pub t1: i64,
        pub t2: i64,
    }

    impl ClockSample {
        pub fn rtt(&self) -> i64 {
            self.t2 - self.t0
        }
        /// server − local, assuming symmetric latency.
        pub fn offset(&self) -> i64 {
            self.t1 - self.t0 - self.rtt() / 2
        }
    }

    /// Clock offset (server − local, ms): median offset of the [`PROBES_USED`] lowest-RTT samples.
    /// `None` without samples. Server time ≈ local time + offset.
    pub fn offset_from_samples(samples: &[ClockSample]) -> Option<i64> {
        let mut s: Vec<&ClockSample> = samples.iter().filter(|s| s.rtt() >= 0).collect();
        if s.is_empty() {
            return None;
        }
        s.sort_by_key(|s| s.rtt());
        s.truncate(PROBES_USED);
        let mut offs: Vec<i64> = s.iter().map(|s| s.offset()).collect();
        offs.sort_unstable();
        let n = offs.len();
        Some(if n % 2 == 1 {
            offs[n / 2]
        } else {
            (offs[n / 2 - 1] + offs[n / 2]) / 2
        })
    }

    /// What a client should do about its playback drift.
    #[derive(Debug, Clone, Copy, PartialEq)]
    pub enum SyncAction {
        /// Within the deadband: play at normal speed.
        None,
        /// Play at this rate (0.97–1.03) until the next correction.
        Rate(f64),
        /// Jump to this position.
        Seek(i64),
    }

    /// Drift correction policy: <40 ms nothing, 40–500 ms rate nudge (sized to cancel the
    /// drift within one [`CORRECTION_INTERVAL_MS`], clamped to 0.97–1.03), >500 ms seek.
    pub fn correction(local_pos_ms: i64, expected_pos_ms: i64) -> SyncAction {
        let drift = local_pos_ms - expected_pos_ms;
        if drift.abs() < DEADBAND_MS {
            SyncAction::None
        } else if drift.abs() <= SEEK_THRESHOLD_MS {
            let rate = 1.0 - drift as f64 / CORRECTION_INTERVAL_MS as f64;
            SyncAction::Rate(rate.clamp(RATE_MIN, RATE_MAX))
        } else {
            SyncAction::Seek(expected_pos_ms)
        }
    }

    /// Position at `now_ms` of playback anchored at (`position_ms`, `anchor_ms`); before a
    /// scheduled start (`anchor_ms` in the future) it stays at `position_ms`.
    pub fn expected_position(
        state: PlayState,
        position_ms: i64,
        anchor_ms: i64,
        now_ms: i64,
    ) -> i64 {
        match state {
            PlayState::Playing => position_ms + (now_ms - anchor_ms).max(0),
            _ => position_ms,
        }
    }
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
    /// At most 300 characters; blank means none.
    #[serde(default)]
    pub description: Option<String>,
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
    /// At most 300 characters; an empty string clears it.
    #[serde(default)]
    pub description: Option<String>,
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

// ---------- Library extras, stats and social ----------

/// A playlist folder (folders nest via `parent_id`); `playlist_ids` are the caller's playlists in it.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PlaylistFolder {
    pub id: Id,
    pub name: String,
    pub parent_id: Option<Id>,
    pub playlist_ids: Vec<Id>,
}

/// `POST /api/v1/playlist-folders`.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct CreateFolder {
    pub name: String,
    #[serde(default)]
    pub parent_id: Option<Id>,
}

/// `PATCH /api/v1/playlist-folders/{id}`: `name` renames; `parent_id` moves (`null` = top level) when `move_to_parent` is true.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct UpdateFolder {
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub parent_id: Option<Id>,
    #[serde(default)]
    pub move_to_parent: bool,
}

/// `PUT /api/v1/playlists/{id}/folder`: `null` removes the playlist from its folder.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SetPlaylistFolder {
    pub folder_id: Option<Id>,
}

/// `PUT /api/v1/tracks/{id}/rating`: 0 clears, 1-5 sets.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
pub struct TrackRating {
    pub rating: u8,
}

/// A search hit inside song lyrics, with a short highlighted excerpt (`[` `]` around matches).
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct LyricsHit {
    pub track: Track,
    pub snippet: String,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum ShareKind {
    Track,
    Album,
    Playlist,
}

impl ShareKind {
    pub fn as_str(self) -> &'static str {
        match self {
            ShareKind::Track => "track",
            ShareKind::Album => "album",
            ShareKind::Playlist => "playlist",
        }
    }
}

/// `POST /api/v1/shares`.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CreateShare {
    pub kind: ShareKind,
    pub id: Id,
    /// None = never expires.
    #[serde(default)]
    pub expires_in_days: Option<u32>,
}

/// A public share link (`url` opens a small web player page).
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ShareLink {
    pub token: String,
    pub url: String,
    pub kind: ShareKind,
    pub target_id: Id,
    /// Track/album/playlist name.
    pub title: String,
    pub owner_id: Id,
    pub owner: String,
    pub created_at: i64,
    pub expires_at: Option<i64>,
    pub views: i64,
}

/// One entry of the listening history.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct HistoryEntry {
    pub id: Id,
    pub played_at: i64,
    pub listened_ms: i64,
    pub skipped: bool,
    pub device_id: Option<String>,
    pub device_name: Option<String>,
    pub track: Track,
}

/// `GET /api/v1/me/scrobble`: which services are linked (tokens are never returned).
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ScrobbleStatus {
    pub listenbrainz: bool,
    pub lastfm: bool,
    /// False when the server has no Last.fm API key configured.
    pub lastfm_available: bool,
    /// Scrobbles waiting to be (re)sent.
    pub pending: i64,
}

/// `PUT /api/v1/me/scrobble`: a value sets the token, an empty string removes it, absent leaves it.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct UpdateScrobble {
    #[serde(default)]
    pub listenbrainz_token: Option<String>,
    #[serde(default)]
    pub lastfm_session_key: Option<String>,
}

/// `GET /api/v1/me/lastfm/auth-url`.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LastfmAuthUrl {
    pub url: String,
}

/// `GET /api/v1/me/lastfm/callback` result.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LastfmLinked {
    /// Last.fm user name.
    pub name: String,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct WrappedArtist {
    pub id: Id,
    pub name: String,
    pub cover_id: Option<String>,
    pub plays: i64,
    pub minutes: i64,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct WrappedTrack {
    pub track: Track,
    pub plays: i64,
    pub minutes: i64,
}

#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct WrappedGenre {
    pub genre: String,
    pub plays: i64,
    pub minutes: i64,
}

/// `GET /api/v1/me/wrapped?year=&month=`: listening summary for a year or a month (UTC).
/// Plays count only non-skipped plays; minutes count everything listened.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Wrapped {
    pub year: i32,
    pub month: Option<u32>,
    /// Period bounds, unix seconds [from, to).
    pub from: i64,
    pub to: i64,
    pub minutes_listened: i64,
    pub total_plays: i64,
    pub days_active: i64,
    pub distinct_tracks: i64,
    pub distinct_artists: i64,
    pub top_artists: Vec<WrappedArtist>,
    pub top_tracks: Vec<WrappedTrack>,
    pub top_genres: Vec<WrappedGenre>,
}

/// `GET/PUT /api/v1/me/privacy`.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Copy, Default, Serialize, Deserialize, PartialEq)]
pub struct PrivacySettings {
    pub share_activity: bool,
}

/// What another (opted-in) user is playing now, or played in the last 15 minutes.
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct FriendActivity {
    pub user_id: Id,
    pub username: String,
    pub track: Track,
    /// Unix seconds of the last update.
    pub at: i64,
    pub playing_now: bool,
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
        // Fields added later default when absent (older peers).
        let p: GroupPermissions = serde_json::from_str(
            r#"{"add":"everyone","skip":"vote","reorder":"host_only","play_pause":"host_only","max_queued_per_member":3,"fair_queue":true}"#,
        )
        .unwrap();
        assert!(!p.guests_can_control);
    }

    use super::sync::*;

    fn sample(offset: i64, up: i64, down: i64, t0: i64) -> ClockSample {
        // local clock = server clock - offset
        ClockSample {
            t0,
            t1: t0 + offset + up,
            t2: t0 + up + down,
        }
    }

    #[test]
    fn offset_uses_lowest_rtt_median() {
        assert_eq!(offset_from_samples(&[]), None);
        let mut s = vec![
            sample(1000, 5, 5, 0),
            sample(1000, 6, 4, 100),
            sample(1000, 4, 6, 200),
            sample(1000, 5, 5, 300),
            sample(1000, 5, 6, 400),
            // High-RTT, asymmetric outliers must be ignored.
            sample(1000, 400, 5, 500),
            sample(1000, 5, 300, 600),
        ];
        let off = offset_from_samples(&s).unwrap();
        assert!((off - 1000).abs() <= 1, "{off}");
        s.truncate(2);
        assert!((offset_from_samples(&s).unwrap() - 1000).abs() <= 1);
        assert_eq!(offset_from_samples(&[sample(-250, 0, 0, 50)]), Some(-250));
    }

    #[test]
    fn correction_policy() {
        assert_eq!(correction(1000, 1000), SyncAction::None);
        assert_eq!(correction(1039, 1000), SyncAction::None);
        assert_eq!(correction(961, 1000), SyncAction::None);
        // Ahead -> slow down, behind -> speed up, within limits.
        match correction(1100, 1000) {
            SyncAction::Rate(r) => assert!((RATE_MIN..1.0).contains(&r)),
            a => panic!("{a:?}"),
        }
        match correction(900, 1000) {
            SyncAction::Rate(r) => assert!(r > 1.0 && r <= RATE_MAX, "{r}"),
            a => panic!("{a:?}"),
        }
        assert_eq!(correction(1500, 1000), SyncAction::Rate(RATE_MIN));
        assert_eq!(correction(500, 1000), SyncAction::Rate(RATE_MAX));
        assert_eq!(correction(1501, 1000), SyncAction::Seek(1000));
        assert_eq!(correction(0, 5000), SyncAction::Seek(5000));
    }

    #[test]
    fn expected_position_handles_schedule() {
        assert_eq!(
            expected_position(PlayState::Playing, 1000, 5000, 6000),
            2000
        );
        // Scheduled start in the future: holds.
        assert_eq!(
            expected_position(PlayState::Playing, 1000, 5000, 4800),
            1000
        );
        assert_eq!(expected_position(PlayState::Paused, 1000, 5000, 9000), 1000);
    }

    #[test]
    fn presets() {
        let p = GroupPermissions::preset(PermissionPreset::HostControls);
        assert_eq!(p.skip, Permission::HostOnly);
        assert_eq!(GroupPermissions::default().skip, Permission::Vote);
    }
}
