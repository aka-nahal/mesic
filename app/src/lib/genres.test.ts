import { describe, expect, it } from 'vitest';
import { albumsInGenre, collectGenres, genreHue, genreKey } from './genres';
import type { Album } from './types';

const album = (id: number, genre: string | null, cover: string | null = `c${id}`): Album => ({
	id, title: `A${id}`, artist_id: 1, artist: 'X', year: 2000, genre, track_count: 1, duration_ms: 1000, cover_id: cover
});

describe('genres', () => {
	it('counts albums per genre, most first, ties by name', () => {
		const g = collectGenres([album(1, 'Rock'), album(2, 'Jazz'), album(3, 'rock'), album(4, null), album(5, ' '), album(6, 'Ambient')]);
		expect(g.map((x) => [x.name, x.count])).toEqual([['Rock', 2], ['Ambient', 1], ['Jazz', 1]]);
	});
	it('keeps up to three distinct covers', () => {
		const g = collectGenres([album(1, 'Pop'), album(2, 'Pop'), album(3, 'Pop', 'c1'), album(4, 'Pop'), album(5, 'Pop', null), album(6, 'Pop')]);
		expect(g[0].covers).toEqual(['c1', 'c2', 'c4']);
	});
	it('caps the list', () => {
		const many = Array.from({ length: 40 }, (_, i) => album(i, `G${i}`));
		expect(collectGenres(many)).toHaveLength(24);
		expect(collectGenres(many, 6)).toHaveLength(6);
	});
	it('treats spellings alike and gives each genre a stable hue', () => {
		expect(genreKey('Hip-Hop')).toBe(genreKey('hip hop'));
		expect(genreHue('Hip-Hop')).toBe(genreHue('hip hop'));
		expect(genreHue('Rock')).toBeGreaterThanOrEqual(0);
		expect(genreHue('Rock')).toBeLessThan(360);
		expect(genreHue('Rock')).not.toBe(genreHue('Jazz'));
	});
	it('filters albums of a genre', () => {
		expect(albumsInGenre([album(1, 'Hip-Hop'), album(2, 'hip hop'), album(3, 'Rock')], 'Hip Hop').map((a) => a.id)).toEqual([1, 2]);
	});
});
