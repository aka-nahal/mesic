// The web player's typed calls (exported as `api` by ../api.ts), made directly against the
// same-origin /api/v1.
import { ApiError } from '../apierror';
import type { Album, Artist, FriendRequestResult, FriendsOverview, HomeSection, Id, Lyrics, Me, PlayReport, Playlist, SearchResults, Session, StreamUrl, Tier, Track, User } from '../types';
import { webCall as call, webUpload } from './http';

const q = encodeURIComponent;
/** Stream URLs as absolute URLs (the server may answer with a path). */
const absolute = (s: StreamUrl): StreamUrl => ({ ...s, url: new URL(s.url, location.origin).href });

export const webApi = {
	async session(): Promise<Session | null> {
		try {
			const { allow_original, ...user } = await call<Me>('GET', 'me');
			return { server: location.origin, user, allowOriginal: allow_original === true };
		} catch (e) {
			if (e instanceof ApiError && e.status === 401) return null;
			throw e;
		}
	},
	async login(_server: string, username: string, password: string): Promise<User> {
		try {
			return await call<User>('POST', 'auth/web-login', { username, password });
		} catch (e) {
			if (e instanceof ApiError && e.status === 401) throw new ApiError(401, 'unauthorized', 'Wrong username or password.');
			if (e instanceof ApiError && e.status === 429) throw new ApiError(429, 'rate_limited', 'Too many attempts. Wait a minute and try again.');
			throw e;
		}
	},
	logout: () => call<void>('POST', 'auth/web-logout'),
	home: () => call<HomeSection[]>('GET', 'home'),
	artists: () => call<Artist[]>('GET', 'artists'),
	artist: (id: Id) => call<{ artist: Artist; albums: Album[] }>('GET', `artists/${id}`),
	albums: (sort: 'newest' | 'name' = 'name') => call<Album[]>('GET', `albums?sort=${q(sort)}`),
	album: (id: Id) => call<{ album: Album; tracks: Track[] }>('GET', `albums/${id}`),
	search: (text: string) => call<SearchResults>('GET', `search?q=${q(text)}`),
	recentSearches: () => call<string[]>('GET', 'search/recent'),
	setLiked: (id: Id, liked: boolean) => call<void>(liked ? 'PUT' : 'DELETE', `tracks/${id}/like`),
	liked: () => call<Track[]>('GET', 'me/liked'),
	playlists: () => call<Playlist[]>('GET', 'playlists'),
	playlist: (id: Id) => call<{ playlist: Playlist; tracks: Track[] }>('GET', `playlists/${id}`),
	createPlaylist: (name: string, description?: string) => call<Playlist>('POST', 'playlists', description ? { name, description } : { name }),
	/** Name, description ("" clears it, ≤ 300 characters) or collaborative flag. */
	updatePlaylist: (id: Id, patch: { name?: string; description?: string; collaborative?: boolean; smart_rules?: unknown }) => call<Playlist>('PATCH', `playlists/${id}`, patch),
	/** Custom cover (JPEG, PNG or WebP, ≤ 5 MB; owner only). */
	setPlaylistCover: (id: Id, file: Blob) => {
		const form = new FormData();
		form.append('file', file);
		return webUpload<unknown>(`playlists/${id}/cover`, form);
	},
	removePlaylistCover: (id: Id) => call<void>('DELETE', `playlists/${id}/cover`),
	playlistAdd: (id: Id, trackIds: Id[]) => call<void>('POST', `playlists/${id}/tracks`, { track_ids: trackIds, position: null }),
	playlistRemove: (id: Id, positions: number[]) => call<void>('DELETE', `playlists/${id}/tracks`, { positions }),
	reportPlay: (report: PlayReport) => call<void>('POST', 'plays', report),
	streamUrl: async (id: Id, tier: Tier) => absolute(await call<StreamUrl>('GET', `tracks/${id}/stream-url?tier=${q(tier)}`)),
	lyrics: (id: Id) => call<Lyrics>('GET', `tracks/${id}/lyrics`),
	// Friends (requests and friendships).
	friends: () => call<FriendsOverview>('GET', 'friends'),
	sendFriendRequest: (username: string) => call<FriendRequestResult>('POST', 'friends/requests', { username }),
	acceptFriend: (userId: Id) => call<void>('POST', `friends/requests/${userId}/accept`),
	declineFriend: (userId: Id) => call<void>('POST', `friends/requests/${userId}/decline`),
	cancelFriendRequest: (userId: Id) => call<void>('DELETE', `friends/requests/${userId}`),
	unfriend: (userId: Id) => call<void>('DELETE', `friends/${userId}`)
};

/** Covers are public on the server (unguessable ids), so `<img>` loads them directly. */
export const webCoverUrl = (coverId: string, size: number) => `/api/v1/covers/${q(coverId)}?size=${size}`;
