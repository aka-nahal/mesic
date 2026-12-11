import { beforeEach, describe, expect, it, vi } from 'vitest';

const setLiked = vi.fn(async (_id: number, _v: boolean) => {});
vi.mock('./api', () => ({ api: { setLiked } }));
vi.mock('./toast.svelte', () => ({ toastError: vi.fn() }));
const { isLiked, toggleLike } = await import('./likes.svelte');

beforeEach(() => setLiked.mockClear());

describe('likes', () => {
	it('shares one liked state between copies of the same track', async () => {
		const row = { id: 58, liked: false };
		const queued = { id: 58, liked: false }; // the queue's own snapshot
		await toggleLike(row);
		expect(setLiked).toHaveBeenLastCalledWith(58, true);
		expect(isLiked(queued)).toBe(true);
		await toggleLike(queued);
		expect(setLiked).toHaveBeenLastCalledWith(58, false);
		expect(isLiked(row)).toBe(false);
	});

	it('puts the old state back when the server refuses', async () => {
		setLiked.mockRejectedValueOnce(new Error('nope'));
		const t = { id: 59, liked: true };
		await toggleLike(t);
		expect(isLiked(t)).toBe(true);
		expect(isLiked(null)).toBe(false);
	});
});
