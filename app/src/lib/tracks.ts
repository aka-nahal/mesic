// Track metadata by id (Connect and group play only send ids), cached for the session.
import { rest } from './rest';
import type { Id, Track } from './types';

const cache = new Map<Id, Promise<Track | null>>();

export function remember(tracks: Track[]) {
	for (const t of tracks) cache.set(t.id, Promise.resolve(t));
}

function cached(id: Id, fetch: () => Promise<Track>): Promise<Track | null> {
	let p = cache.get(id);
	if (!p) {
		p = fetch().catch(() => {
			cache.delete(id);
			return null;
		});
		cache.set(id, p);
	}
	return p;
}

export const getTrack = (id: Id): Promise<Track | null> => cached(id, () => rest<Track>('GET', `tracks/${id}`));

/** A track playing or queued in group session `code`: works with the guest pass too. Members
 *  fall back to the library endpoint (older servers). */
export function getSessionTrack(code: string, id: Id, guest: boolean): Promise<Track | null> {
	const viaSession = () => rest<Track>('GET', `group/${encodeURIComponent(code)}/tracks/${id}`, undefined, guest);
	return cached(id, guest ? viaSession : () => viaSession().catch(() => rest<Track>('GET', `tracks/${id}`)));
}

/** Fetches several ids, at most `parallel` at a time; unknown ids are dropped. */
export async function getTracks(ids: Id[], parallel = 6): Promise<Track[]> {
	const out: (Track | null)[] = new Array(ids.length).fill(null);
	let next = 0;
	const worker = async () => {
		while (next < ids.length) {
			const i = next++;
			out[i] = await getTrack(ids[i]);
		}
	};
	await Promise.all(Array.from({ length: Math.min(parallel, ids.length) }, worker));
	return out.filter((t): t is Track => !!t);
}

/** Placeholder while metadata loads. */
export const stubTrack = (id: Id, duration_ms = 0): Track => ({
	id, title: 'Loading…', artist: '', artist_id: 0, album: '', album_id: 0, track_no: null, disc_no: null,
	year: null, genre: null, duration_ms, cover_id: null, gain_db: null, liked: false
});
