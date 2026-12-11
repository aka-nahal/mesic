import { describe, expect, it, vi } from 'vitest';

const playlists = vi.fn(async (): Promise<unknown[]> => [{ id: 1, name: 'Mine' }]);
vi.mock('./api', () => ({ api: { playlists } }));
const { library } = await import('./library.svelte');

describe('library playlists', () => {
	it('reports a failed load instead of an empty list, and loads again when asked', async () => {
		playlists.mockRejectedValueOnce(new Error('500'));
		await library.load();
		expect(library.failed).toBe(true);
		expect(library.loaded).toBe(false);
		expect(library.playlists).toEqual([]);
		await library.load();
		expect(playlists).toHaveBeenCalledTimes(2);
		expect(library.failed).toBe(false);
		expect(library.loaded).toBe(true);
		expect(library.playlists.length).toBe(1);
		await library.load(); // loaded: no new request
		expect(playlists).toHaveBeenCalledTimes(2);
	});
});
