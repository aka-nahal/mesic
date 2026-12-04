// Mirrors crates/core/src/lib.rs (the API contract).
export type Id = number;
export type Tier = 'low' | 'normal' | 'high' | 'original';

export interface Artist { id: Id; name: string; album_count: number; cover_id: string | null }
export interface Album {
	id: Id; title: string; artist_id: Id; artist: string; year: number | null; genre: string | null;
	track_count: number; duration_ms: number; cover_id: string | null;
}
export interface Track {
	id: Id; title: string; artist_id: Id; artist: string; album_id: Id; album: string;
	track_no: number | null; disc_no: number | null; year: number | null; genre: string | null;
	duration_ms: number; cover_id: string | null; gain_db: number | null; liked: boolean;
}
export interface Playlist {
	id: Id; name: string; owner_id: Id; owner: string; track_count: number; duration_ms: number;
	collaborative: boolean; smart_rules: unknown; cover_id: string | null;
}
export interface User { id: Id; username: string; role: 'admin' | 'user' }

type Tagged<K extends string, T> = T & { kind: K };
export type Item = Tagged<'track', Track> | Tagged<'album', Album> | Tagged<'artist', Artist> | Tagged<'playlist', Playlist> | Tagged<'mix', Mix>;
export interface HomeSection { id: string; title: string; items: Item[] }
export interface SearchResults { top: Item | null; tracks: Track[]; artists: Artist[]; albums: Album[]; playlists: Playlist[] }

export interface LyricLine { time_ms: number | null; text: string }
export interface Lyrics { synced: boolean; lines: LyricLine[]; source: string }
export interface StreamUrl { url: string; expires_at: number }
export interface PlayReport { track_id: Id; listened_ms: number; skipped: boolean; played_at: number }
export interface DeviceInfo { id: string; name: string; platform: string; active: boolean }
export interface Session { server: string; user: User }

// Downloads (src-tauri/src/downloads.rs)
export type DlState = 'queued' | 'downloading' | 'done' | 'failed';
export type LockReason = 'checkin' | 'revoked' | 'disabled';
export interface DlItem { track: Track; state: DlState; source: 'manual' | 'liked'; bytes: number; total: number | null; error: string | null; done_at: number | null }
export interface DlSettings { tier: Tier; wifi_only: boolean; auto_liked: boolean; limit_mb: number }
export interface DlStatus {
	locked: LockReason | null; last_checkin: number | null; checkin_days: number; online: boolean;
	used_bytes: number; pending_sync: number; settings: DlSettings;
}

// Recommendations
export interface Mix { id: string; title: string; description: string; tracks: Track[]; cover_ids: string[]; generated_at?: number }
export type ShuffleItem = Track & { recommended: boolean };

// Stats and social
export type ShareKind = 'track' | 'album' | 'playlist';
export interface ShareLink { token: string; url: string; kind?: ShareKind; target_id?: Id; title?: string; expires_at?: number | null }
export interface HistoryEntry { id: Id; played_at: number; listened_ms: number; skipped: boolean; device_id: string | null; device_name: string | null; track: Track }
export interface ScrobbleStatus { listenbrainz: boolean; lastfm: boolean; lastfm_available: boolean; pending: number }
export interface WrappedArtist { id: Id; name: string; cover_id: string | null; plays: number; minutes: number }
export interface WrappedTrack { track: Track; plays: number; minutes: number }
export interface WrappedGenre { genre: string; plays: number; minutes: number }
export interface Wrapped {
	year: number; month: number | null; from: number; to: number; minutes_listened: number; total_plays: number;
	days_active: number; distinct_tracks: number; distinct_artists: number;
	top_artists: WrappedArtist[]; top_tracks: WrappedTrack[]; top_genres: WrappedGenre[];
}
export interface PrivacySettings { share_activity: boolean }
export interface FriendActivity { user_id: Id; username: string; track: Track; at: number; playing_now: boolean }

// WebSocket protocol (ClientMsg / ServerMsg, tagged by `type`)
export type PlayState = 'playing' | 'paused' | 'stopped';
export interface PlaybackState {
	track_id: Id | null; state: PlayState; position_ms: number; server_time_ms: number;
	queue: Id[]; device_id: string | null; volume: number;
}
export type RemoteCommand =
	| { type: 'play'; track_id: Id | null; position_ms: number | null }
	| { type: 'pause' } | { type: 'next' } | { type: 'previous' }
	| { type: 'seek'; position_ms: number }
	| { type: 'volume'; volume: number };
export type GroupMode = 'jam' | 'listen_together';
export type Permission = 'host_only' | 'everyone' | 'vote';
export type PermissionPreset = 'party' | 'democratic' | 'host_controls';
export interface GroupPermissions {
	add: Permission; skip: Permission; reorder: Permission; play_pause: Permission;
	max_queued_per_member: number; fair_queue: boolean; guests_can_control: boolean;
}
export interface GroupMember { id: string; name: string; user_id: Id | null; is_host: boolean; is_guest: boolean; joined_at: number; connected: boolean }
export interface QueueItem { item_id: string; track_id: Id; added_by: string; added_by_name: string; votes: number; duration_ms: number }
export interface GroupState {
	code: string; mode: GroupMode; locked: boolean; members: GroupMember[]; permissions: GroupPermissions;
	now_playing: QueueItem | null; state: PlayState; position_ms: number; server_time_ms: number;
	queue: QueueItem[]; skip_votes: number;
}
export interface GroupRecap { code: string; tracks_played: Id[]; contributors: { member_id: string; name: string; tracks_added: number }[]; started_at: number; ended_at: number }
export type ClientMsg =
	| { type: 'update_playback'; state: PlaybackState }
	| { type: 'command'; target_device: string; command: RemoteCommand }
	| { type: 'transfer'; target_device: string }
	| { type: 'group_join'; code: string } | { type: 'group_leave' }
	| { type: 'group_add'; track_id: Id } | { type: 'group_remove'; item_id: string }
	| { type: 'group_move'; item_id: string; to_index: number } | { type: 'group_upvote'; item_id: string }
	| { type: 'group_vote_skip' } | { type: 'group_play' } | { type: 'group_pause' }
	| { type: 'group_seek'; position_ms: number } | { type: 'group_next' }
	| { type: 'group_react'; emoji: string } | { type: 'group_chat'; text: string }
	| { type: 'group_kick'; member_id: string } | { type: 'group_lock'; locked: boolean }
	| { type: 'group_set_permissions'; permissions: GroupPermissions }
	| { type: 'group_pass_host'; member_id: string } | { type: 'group_end' }
	| { type: 'group_track_ended'; item_id: string };
export type ServerMsg =
	| { type: 'welcome'; version: number; device_id: string; server_time_ms: number }
	| { type: 'playback'; state: PlaybackState }
	| { type: 'command'; from_device: string; command: RemoteCommand }
	| { type: 'group'; state: GroupState }
	| { type: 'group_scheduled'; track_id: Id; position_ms: number; at_server_ms: number }
	| { type: 'group_reaction'; member_id: string; emoji: string }
	| { type: 'group_chat'; member_id: string; name: string; text: string; at: number }
	| { type: 'group_ended'; reason: string }
	| { type: 'group_joined'; member_id: string }
	| { type: 'group_vote'; action: string; votes: number; needed: number }
	| { type: 'group_recap'; recap: GroupRecap }
	| { type: 'error'; code: string; message: string };
