// The web player's side of `api` (see ../api.ts): the same calls as the app's Rust commands,
// made directly against the same-origin /api/v1. Downloads need the app and are not offered.
import { ApiError } from '../apierror';
import type { Album, Artist, DlItem, DlSettings, DlStatus, HomeSection, Id, Lyrics, PlayReport, Playlist, SearchResults, Session, StreamUrl, Tier, Track, User } from '../types';
import { webCall as call } from './http';

const q = encodeURIComponent;
const noDownloads = async (): Promise<never> => {
	throw new ApiError(null, 'unsupported', 'Downloads need the Mesic app');
};
/** Stream URLs as absolute URLs (the server may answer with a path). */
const absolute = (s: StreamUrl): StreamUrl => ({ ...s, url: new URL(s.url, location.origin).href });

export const webApi = {
	async session(): Promise<Session | null> {
		try {
			return { server: location.origin, user: await call<User>('GET', 'me') };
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
	createPlaylist: (name: string) => call<Playlist>('POST', 'playlists', { name }),
	playlistAdd: (id: Id, trackIds: Id[]) => call<void>('POST', `playlists/${id}/tracks`, { track_ids: trackIds, position: null }),
	playlistRemove: (id: Id, positions: number[]) => call<void>('DELETE', `playlists/${id}/tracks`, { positions }),
	reportPlay: (report: PlayReport) => call<void>('POST', 'plays', report),
	streamUrl: async (id: Id, tier: Tier) => absolute(await call<StreamUrl>('GET', `tracks/${id}/stream-url?tier=${q(tier)}`)),
	groupStreamUrl: async (code: string, trackId: Id, tier: Tier, _guest: boolean) =>
		absolute(await call<StreamUrl>('GET', `group/${q(code)}/stream-url/${trackId}?tier=${q(tier)}`)),
	lyrics: (id: Id) => call<Lyrics>('GET', `tracks/${id}/lyrics`),
	platform: async () => 'web',
	dlStatus: noDownloads as () => Promise<DlStatus>,
	dlList: async (): Promise<DlItem[]> => [],
	dlAdd: noDownloads as (tracks: Track[]) => Promise<void>,
	dlRemove: noDownloads as (ids: Id[]) => Promise<void>,
	dlRetry: noDownloads as (ids: Id[]) => Promise<void>,
	dlSetSettings: noDownloads as (settings: DlSettings) => Promise<void>,
	dlSetNetwork: async (_cellular: boolean) => {},
	dlCheckin: noDownloads as () => Promise<DlStatus>,
	dlLocalUrl: async (_id: Id): Promise<string | null> => null
};

/** Covers are public on the server (unguessable ids), so `<img>` loads them directly. */
export const webCoverUrl = (coverId: string, size: number) => `/api/v1/covers/${q(coverId)}?size=${size}`;
