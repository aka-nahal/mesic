import { describe, expect, it, vi } from 'vitest';
import { ApiError } from './apierror';

const player = $state({ current: null as { id: number } | null });
const lyrics = vi.fn(async (_id: number): Promise<unknown> => null);
vi.mock('./api', () => ({ api: { lyrics } }));
vi.mock('./playback.svelte', () => ({ playback: player }));
const { nowLyrics } = await import('./nowlyrics.svelte');

const settle = async () => {
	for (let i = 0; i < 10; i++) await Promise.resolve();
};
const LYR = { synced: false, lines: [{ time_ms: null, text: 'la' }], source: 'embedded' };

describe('now playing lyrics', () => {
	it('does not remember a failed request as "no lyrics"', async () => {
		lyrics.mockRejectedValueOnce(new ApiError(503, 'http_error', 'down'));
		player.current = { id: 1 };
		void nowLyrics.lyrics;
		await settle();
		expect(nowLyrics.loaded).toBe(true);
		expect(nowLyrics.lyrics).toBeNull();
		// Another song, then back: asked again, and this time it works.
		player.current = { id: 2 };
		void nowLyrics.lyrics;
		await settle();
		lyrics.mockResolvedValueOnce(LYR);
		player.current = { id: 1 };
		void nowLyrics.lyrics;
		await settle();
		expect(nowLyrics.lyrics).toEqual(LYR);
		expect(lyrics.mock.calls.filter(([id]) => id === 1).length).toBe(2);
	});

	it('remembers "not found"', async () => {
		lyrics.mockRejectedValueOnce(new ApiError(404, 'not_found', 'Not found'));
		player.current = { id: 3 };
		void nowLyrics.lyrics;
		await settle();
		player.current = { id: 2 };
		void nowLyrics.lyrics;
		await settle();
		player.current = { id: 3 };
		void nowLyrics.lyrics;
		await settle();
		expect(lyrics.mock.calls.filter(([id]) => id === 3).length).toBe(1);
	});
});
