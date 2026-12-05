// In the app all server calls go through Rust (tokens never reach the webview). In a browser
// (the web player served by the server) the same calls are same-origin fetches with an httpOnly
// session cookie (see web/api.ts).
import { invoke } from '@tauri-apps/api/core';
import { isTauri } from './platform';
import { webApi, webCoverUrl } from './web/api';
import type { Album, Artist, DlItem, DlSettings, DlStatus, HomeSection, Id, Lyrics, PlayReport, Playlist, SearchResults, Session, StreamUrl, Tier, Track, User } from './types';

const tauriApi = {
	session: () => invoke<Session | null>('session'),
	login: (server: string, username: string, password: string) => invoke<User>('login', { server, username, password }),
	logout: () => invoke<void>('logout'),
	home: () => invoke<HomeSection[]>('home'),
	artists: () => invoke<Artist[]>('artists'),
	artist: (id: Id) => invoke<{ artist: Artist; albums: Album[] }>('artist', { id }),
	albums: (sort: 'newest' | 'name' = 'name') => invoke<Album[]>('albums', { sort }),
	album: (id: Id) => invoke<{ album: Album; tracks: Track[] }>('album', { id }),
	search: (q: string) => invoke<SearchResults>('search', { q }),
	recentSearches: () => invoke<string[]>('recent_searches'),
	setLiked: (id: Id, liked: boolean) => invoke<void>('set_liked', { id, liked }),
	liked: () => invoke<Track[]>('liked'),
	playlists: () => invoke<Playlist[]>('playlists'),
	playlist: (id: Id) => invoke<{ playlist: Playlist; tracks: Track[] }>('playlist', { id }),
	createPlaylist: (name: string) => invoke<Playlist>('create_playlist', { name }),
	playlistAdd: (id: Id, trackIds: Id[]) => invoke<void>('playlist_add', { id, trackIds }),
	playlistRemove: (id: Id, positions: number[]) => invoke<void>('playlist_remove', { id, positions }),
	reportPlay: (report: PlayReport) => invoke<void>('report_play', { report }),
	streamUrl: (id: Id, tier: Tier) => invoke<StreamUrl>('stream_url', { id, tier }),
	/** A group session track's stream URL (account token, or the guest pass when `guest`). */
	groupStreamUrl: (code: string, trackId: Id, tier: Tier, guest: boolean) => invoke<StreamUrl>('group_stream_url', { code, trackId, tier, guest }),
	lyrics: (id: Id) => invoke<Lyrics>('lyrics', { id }),
	platform: () => invoke<string>('platform'),
	// Encrypted downloads (played back through the in-app localhost server).
	dlStatus: () => invoke<DlStatus>('dl_status'),
	dlList: () => invoke<DlItem[]>('dl_list'),
	dlAdd: (tracks: Track[]) => invoke<void>('dl_add', { tracks }),
	dlRemove: (ids: Id[]) => invoke<void>('dl_remove', { ids }),
	dlRetry: (ids: Id[]) => invoke<void>('dl_retry', { ids }),
	dlSetSettings: (settings: DlSettings) => invoke<void>('dl_set_settings', { settings }),
	dlSetNetwork: (cellular: boolean) => invoke<void>('dl_set_network', { cellular }),
	dlCheckin: () => invoke<DlStatus>('dl_checkin'),
	dlLocalUrl: (id: Id) => invoke<string | null>('dl_local_url', { id })
};

export const api: typeof tauriApi = isTauri ? tauriApi : webApi;

const covers = new Map<string, Promise<string>>();
/** Cover art: an in-memory blob URL in the app (fetched through Rust), the plain URL in a browser. */
export function coverUrl(coverId: string | null | undefined, size = 300): Promise<string> | null {
	if (!coverId) return null;
	if (!isTauri) return Promise.resolve(webCoverUrl(coverId, size));
	const key = `${coverId}@${size}`;
	let p = covers.get(key);
	if (!p) {
		p = invoke<ArrayBuffer>('cover', { coverId, size }).then((b) => URL.createObjectURL(new Blob([b])));
		p.catch(() => covers.delete(key));
		covers.set(key, p);
	}
	return p;
}

export const fmtTime = (ms: number) => {
	const s = Math.max(0, Math.floor(ms / 1000));
	return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
};
