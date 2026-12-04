// Stats and social endpoints (history, Wrapped, scrobbling, sharing, ratings, friends).
import { qs, rest, restOr } from './rest';
import { toast, toastError } from './toast.svelte';
import type { FriendActivity, HistoryEntry, Id, PrivacySettings, ScrobbleStatus, ShareKind, ShareLink, User, Wrapped } from './types';

export async function copyText(text: string) {
	try {
		await navigator.clipboard.writeText(text);
		return true;
	} catch {
		return false;
	}
}

/** Creates a public share link and copies it. */
export async function share(kind: ShareKind, id: Id, expiresInDays: number | null = null) {
	try {
		const s = await rest<ShareLink>('POST', 'shares', { kind, id, expires_in_days: expiresInDays });
		toast((await copyText(s.url)) ? 'Link copied' : s.url, 'info', 6000);
		return s;
	} catch (e) {
		toastError(e);
		return null;
	}
}

export const myShares = () => restOr<ShareLink[]>([], 'GET', 'shares');
export const deleteShare = (token: string) => rest<void>('DELETE', `shares/${encodeURIComponent(token)}`);

export const getRating = (id: Id) => restOr<{ rating: number }>({ rating: 0 }, 'GET', `tracks/${id}/rating`).then((r) => r.rating);
export const setRating = (id: Id, rating: number) => rest<void>('PUT', `tracks/${id}/rating`, { rating });

export const history = (before?: number, limit = 50) => restOr<HistoryEntry[]>([], 'GET', `me/history${qs({ before, limit })}`);
export const wrapped = (year: number, month: number | null) => rest<Wrapped>('GET', `me/wrapped${qs({ year, month, limit: 10 })}`);

export const privacy = () => restOr<PrivacySettings>({ share_activity: false }, 'GET', 'me/privacy');
export const setPrivacy = (p: PrivacySettings) => rest<PrivacySettings>('PUT', 'me/privacy', p);
export const friendActivity = () => restOr<FriendActivity[]>([], 'GET', 'friends/activity');

export const scrobbleStatus = () => restOr<ScrobbleStatus | null>(null, 'GET', 'me/scrobble');
/** A token sets it, '' removes it. */
export const setListenBrainz = (token: string) => rest<ScrobbleStatus>('PUT', 'me/scrobble', { listenbrainz_token: token });
export const unlinkLastfm = () => rest<ScrobbleStatus>('PUT', 'me/scrobble', { lastfm_session_key: '' });
/** Last.fm sends the browser back to `cb` with ?token=, which the app passes to `lastfmCallback`. */
export const lastfmAuthUrl = (cb: string) => rest<{ url: string }>('GET', `me/lastfm/auth-url${qs({ cb })}`).then((r) => r.url);
export const lastfmCallback = (token: string) => rest<{ name: string }>('GET', `me/lastfm/callback${qs({ token })}`);

export const collaborators = (playlist: Id) => restOr<User[]>([], 'GET', `playlists/${playlist}/collaborators`);
export const addCollaborator = (playlist: Id, username: string) => rest<void>('POST', `playlists/${playlist}/collaborators`, { username });
export const removeCollaborator = (playlist: Id, userId: Id) => rest<void>('DELETE', `playlists/${playlist}/collaborators/${userId}`);
export const updatePlaylist = (id: Id, patch: { name?: string; collaborative?: boolean; smart_rules?: unknown }) => rest<unknown>('PATCH', `playlists/${id}`, patch);
