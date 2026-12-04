import { describe, expect, it } from 'vitest';
import { advance, back, current, enqueue, move, newQueue, playNext, remove, setShuffle, setTracks, upcoming } from './queue';
import { lineAt } from './lyrics';
import type { Track } from './types';

const t = (id: number) => ({ id, title: `t${id}` }) as Track;
const ids = (q: ReturnType<typeof newQueue>) => q.items.map((i) => i.track.id);

describe('queue', () => {
	it('next/prev and repeat all', () => {
		const q = newQueue();
		setTracks(q, [t(1), t(2), t(3)], 1);
		expect(advance(q, false)).toBe(true);
		expect(current(q)?.id).toBe(3);
		expect(advance(q, true)).toBe(false);
		q.repeat = 'all';
		expect(upcoming(q)?.id).toBe(1);
		advance(q, true);
		expect(current(q)?.id).toBe(1);
		back(q);
		expect(current(q)?.id).toBe(3);
	});

	it('repeat one repeats on auto advance only', () => {
		const q = newQueue();
		setTracks(q, [t(1), t(2)]);
		q.repeat = 'one';
		advance(q, true);
		expect(current(q)?.id).toBe(1);
		advance(q, false);
		expect(current(q)?.id).toBe(2);
	});

	it('play next inserts after current, add appends', () => {
		const q = newQueue();
		setTracks(q, [t(1), t(2), t(3)]);
		enqueue(q, [t(9)]);
		playNext(q, [t(7), t(8)]);
		expect(ids(q)).toEqual([1, 7, 8, 2, 3, 9]);
		move(q, 0, 2);
		expect(current(q)?.id).toBe(1);
		expect(q.index).toBe(2);
		remove(q, 0);
		expect(current(q)?.id).toBe(1);
	});

	it('shuffle keeps current first and restores order', () => {
		const q = newQueue();
		setTracks(q, [1, 2, 3, 4, 5, 6].map(t), 3);
		setShuffle(q, true, () => 0.3);
		expect(q.index).toBe(0);
		expect(current(q)?.id).toBe(4);
		expect([...ids(q)].sort()).toEqual([1, 2, 3, 4, 5, 6]);
		enqueue(q, [t(7)]);
		setShuffle(q, false);
		expect(ids(q)).toEqual([1, 2, 3, 4, 5, 6, 7]);
		expect(current(q)?.id).toBe(4);
	});

	it('play next while shuffled still comes next after unshuffle', () => {
		const q = newQueue();
		setTracks(q, [1, 2, 3, 4].map(t));
		setShuffle(q, true, () => 0.3);
		playNext(q, [t(9)]);
		expect(upcoming(q)?.id).toBe(9);
		setShuffle(q, false);
		expect(ids(q)).toEqual([1, 9, 2, 3, 4]);
		expect(upcoming(q)?.id).toBe(9);
	});
});

describe('lyrics', () => {
	const lines = [0, 1000, 5000, 9000].map((time_ms) => ({ time_ms, text: '' }));
	it('finds the active line', () => {
		expect(lineAt(lines, -1)).toBe(-1);
		expect(lineAt(lines, 0)).toBe(0);
		expect(lineAt(lines, 4999)).toBe(1);
		expect(lineAt(lines, 99999)).toBe(3);
		expect(lineAt([], 10)).toBe(-1);
	});
});
