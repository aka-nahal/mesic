// Search's "Browse" grid: the library's genres, collected from the album list (there is no
// genres endpoint), with a stable colour per genre.
import type { Album } from './types';

export interface Genre {
	name: string;
	/** Albums in this genre. */
	count: number;
	/** Up to three covers of its albums, for the tile art. */
	covers: string[];
	/** Hue (0–360) of the tile. */
	hue: number;
}

/** Same genre whatever the spelling ("hip hop" and "Hip-Hop"). */
export const genreKey = (g: string) => g.trim().toLowerCase().replace(/[\s_-]+/g, ' ');

/** A stable hue for a genre name. */
export function genreHue(name: string): number {
	let h = 2166136261;
	for (const c of genreKey(name)) h = Math.imul(h ^ c.charCodeAt(0), 16777619) >>> 0;
	return h % 360;
}

/** Genres with the most albums first (ties by name), at most `max`. */
export function collectGenres(albums: Album[], max = 24): Genre[] {
	const by = new Map<string, Genre>();
	for (const a of albums) {
		const raw = a.genre?.trim();
		if (!raw) continue;
		const k = genreKey(raw);
		let g = by.get(k);
		if (!g) by.set(k, (g = { name: raw, count: 0, covers: [], hue: genreHue(raw) }));
		g.count++;
		if (a.cover_id && g.covers.length < 3 && !g.covers.includes(a.cover_id)) g.covers.push(a.cover_id);
	}
	return [...by.values()].sort((x, y) => y.count - x.count || x.name.localeCompare(y.name)).slice(0, max);
}

/** The albums of one genre (newest first when the list is). */
export const albumsInGenre = (albums: Album[], genre: string) => albums.filter((a) => a.genre && genreKey(a.genre) === genreKey(genre));

/** Tile background: two stops at the signature gradient's chroma around the genre's hue. */
export const genreGradient = (hue: number) => `linear-gradient(135deg, oklch(0.56 0.17 ${hue}) 0%, oklch(0.36 0.13 ${(hue + 35) % 360}) 100%)`;
