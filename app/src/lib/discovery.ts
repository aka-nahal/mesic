// Recommendations: radio, autoplay, mixes, smart shuffle. Endpoints may be missing on older
// servers; callers get empty results then.
import { qs, rest, restOr } from './rest';
import type { Id, Mix, ShuffleItem, Track } from './types';

export type Seed = { track: Id } | { artist: Id } | { album: Id };

export function radio(seed: Seed, exclude: Id[] = [], limit = 50): Promise<Track[]> {
	const p = 'track' in seed ? { seed_track: seed.track } : 'artist' in seed ? { seed_artist: seed.artist } : { seed_album: seed.album };
	return restOr<Track[]>([], 'GET', `radio${qs({ ...p, limit, exclude: exclude.slice(-200).join(',') })}`);
}

/** Tracks to continue with after `recent` (most recent last). */
export const autoplayAfter = (recent: Id[]) => restOr<Track[]>([], 'GET', `autoplay${qs({ after: recent.join(','), limit: 20 })}`);

export const mixes = () => restOr<Mix[]>([], 'GET', 'mixes');
export const discoverWeekly = () => restOr<Mix | null>(null, 'GET', 'mixes/discover-weekly');

export async function mix(id: string): Promise<Mix | null> {
	if (id === 'discover-weekly') return discoverWeekly();
	try {
		return await rest<Mix>('GET', `mixes/${encodeURIComponent(id)}`);
	} catch {
		return (await mixes()).find((m) => m.id === id) ?? null;
	}
}

/** Playlist order with recommendations mixed in (`recommended` marks them). */
export const smartShuffle = (playlistId: Id) => restOr<ShuffleItem[] | null>(null, 'POST', `playlists/${playlistId}/smart-shuffle`);

/** "Made for you": the server's mixes plus Discover Weekly, without duplicates. */
export async function madeForYou(): Promise<Mix[]> {
	const [all, dw] = await Promise.all([mixes().catch(() => []), discoverWeekly().catch(() => null)]);
	const out = [...all];
	if (dw && !out.some((m) => m.id === dw.id)) out.push(dw);
	return out.filter((m) => m.tracks.length);
}
