import { describe, expect, it } from 'vitest';
import { collectionState, fmtBytes, pickEvictions } from './dl';
import type { DlItem, DlState, Track } from './types';

const item = (id: number, state: DlState, bytes = 0, done_at: number | null = null) =>
	({ track: { id } as Track, state, source: 'manual', bytes, total: null, error: null, done_at }) as DlItem;

describe('downloads', () => {
	it('storage-limit eviction picks the oldest first', () => {
		const items = [item(1, 'done', 40, 300), item(2, 'done', 40, 100), item(3, 'downloading', 999), item(4, 'done', 40, 200), item(5, 'done', 40, 400)];
		expect(pickEvictions(items, 160).map((i) => i.track.id)).toEqual([]);
		expect(pickEvictions(items, 100).map((i) => i.track.id)).toEqual([2, 4]);
		expect(pickEvictions(items, 1).map((i) => i.track.id)).toEqual([2, 4, 1, 5]);
		expect(pickEvictions(items, 0)).toEqual([]); // 0 = no limit
	});

	it('collection state', () => {
		const m = new Map([1, 2, 3].map((id, i) => [id, item(id, (['done', 'queued', 'failed'] as const)[i])]));
		expect(collectionState([1], m)).toBe('done');
		expect(collectionState([1, 2], m)).toBe('active');
		expect(collectionState([1, 3], m)).toBe('partial');
		expect(collectionState([3, 9], m)).toBe('none');
		expect(collectionState([], m)).toBe('none');
	});

	it('formats sizes', () => {
		expect(fmtBytes(512 * 1024)).toBe('512 KB');
		expect(fmtBytes(5.5 * 1024 ** 2)).toBe('5.5 MB');
		expect(fmtBytes(2.5 * 1024 ** 3)).toBe('2.5 GB');
	});
});
