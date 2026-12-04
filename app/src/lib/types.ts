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
export type Item = Tagged<'track', Track> | Tagged<'album', Album> | Tagged<'artist', Artist> | Tagged<'playlist', Playlist>;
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
