import { describe, expect, it, vi } from 'vitest';
import { createPager } from './pager.svelte';

describe('pager', () => {
	it('loads a page per request, from the last item on', async () => {
		const fetchPage = vi.fn(async (before: number | undefined, limit: number) => Array.from({ length: limit }, (_, i) => (before ?? 1000) - i - 1));
		const p = createPager(fetchPage, (n) => n, 3);
		await Promise.all([p.more(), p.more()]); // a second call while busy does nothing
		expect(fetchPage).toHaveBeenCalledTimes(1);
		expect(p.items).toEqual([999, 998, 997]);
		await p.more();
		expect(fetchPage).toHaveBeenLastCalledWith(997, 3);
		expect(p.items.length).toBe(6);
		expect(p.done).toBe(false);
	});

	it('keeps a failure until asked again, and stops at a short page', async () => {
		const fetchPage = vi.fn(async (): Promise<number[]> => {
			throw new Error('500');
		});
		const p = createPager(fetchPage, (n: number) => n, 50);
		await p.more();
		expect(fetchPage).toHaveBeenCalledTimes(1);
		expect(p).toMatchObject({ failed: true, started: true, busy: false, items: [] });
		fetchPage.mockResolvedValueOnce([5, 4]);
		await p.more();
		expect(p).toMatchObject({ failed: false, done: true, items: [5, 4] });
		await p.more();
		expect(fetchPage).toHaveBeenCalledTimes(2);
	});
});
