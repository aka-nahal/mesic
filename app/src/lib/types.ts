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
	/** Owner's description (≤ 300 characters); null or absent when unset. */
	description?: string | null;
}
export interface User { id: Id; username: string; role: 'admin' | 'user' }

type Tagged<K extends string, T> = T & { kind: K };
export type Item = Tagged<'track', Track> | Tagged<'album', Album> | Tagged<'artist', Artist> | Tagged<'playlist', Playlist> | Tagged<'mix', Mix>;
export interface HomeSection { id: string; title: string; items: Item[] }
export interface SearchResults { top: Item | null; tracks: Track[]; artists: Artist[]; albums: Album[]; playlists: Playlist[] }

export interface LyricLine { time_ms: number | null; text: string }
export interface Lyrics { synced: boolean; lines: LyricLine[]; source: string }
/** `GET tracks/{id}/stream-url`: the optional fields describe what the URL serves (older servers leave them out). */
export interface StreamUrl {
	url: string; expires_at: number; tier?: Tier; codec?: string; bitrate_kbps?: number; sample_rate?: number; lossless?: boolean;
}
export interface PlayReport { track_id: Id; listened_ms: number; skipped: boolean; played_at: number }
/** `GET /me`: the user plus what this server allows. */
export type Me = User & { allow_original?: boolean };
export interface Session { server: string; user: User; /** `tier=original` streams are allowed (admin setting). */ allowOriginal: boolean }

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
export interface FriendActivity { user_id: Id; username: string; track: Track; at: number; playing_now: boolean; /** Where they are in the track (newer servers, playing now). */ position_ms?: number | null }
/** Another user in the friends lists; `since` is unix seconds (request sent, or friendship accepted). */
export interface FriendEntry { user_id: Id; username: string; since: number }
export interface FriendsOverview { friends: FriendEntry[]; incoming: FriendEntry[]; outgoing: FriendEntry[] }
/** `pending`, or `accepted` when they had already asked you. */
export interface FriendRequestResult { status: 'pending' | 'accepted'; user: FriendEntry }

/** Where playback started (Now Playing's "PLAYING FROM ALBUM"). */
export type PlayFromKind = 'album' | 'playlist' | 'mix' | 'artist' | 'search' | 'liked' | 'radio' | 'history' | 'friends' | 'home' | 'queue';
export interface PlayFrom { kind: PlayFromKind; title: string; href?: string }
