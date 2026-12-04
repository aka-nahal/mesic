// Pure queue logic shared by every playback engine.
import type { Track } from './types';

export type Repeat = 'off' | 'all' | 'one';
export interface QItem { key: number; track: Track }
export interface Queue { items: QItem[]; index: number; repeat: Repeat; orig: QItem[] | null }

let seq = 0;
const wrap = (tracks: Track[]): QItem[] => tracks.map((track) => ({ key: ++seq, track }));

export const newQueue = (): Queue => ({ items: [], index: -1, repeat: 'off', orig: null });
export const current = (q: Queue): Track | undefined => q.items[q.index]?.track;

export function setTracks(q: Queue, tracks: Track[], start = 0, shuffle = false) {
	q.items = wrap(tracks);
	q.index = tracks.length ? start : -1;
	q.orig = null;
	if (shuffle) setShuffle(q, true);
}

/** Index that follows the current one; -1 when playback should stop. `auto` = track ended by itself. */
export function nextIndex(q: Queue, auto: boolean): number {
	if (q.index < 0) return -1;
	if (auto && q.repeat === 'one') return q.index;
	if (q.index + 1 < q.items.length) return q.index + 1;
	return q.repeat === 'off' ? -1 : 0;
}

export function advance(q: Queue, auto: boolean): boolean {
	const i = nextIndex(q, auto);
	if (i < 0) return false;
	q.index = i;
	return true;
}

export function back(q: Queue) {
	if (q.index > 0) q.index--;
	else if (q.repeat === 'all' && q.items.length) q.index = q.items.length - 1;
}

export const upcoming = (q: Queue): Track | undefined => q.items[nextIndex(q, true)]?.track;

export function playNext(q: Queue, tracks: Track[]) {
	const added = wrap(tracks);
	if (q.orig) {
		// Shuffled: also place them after the current track in the original order, so they
		// still come next once shuffle is turned off.
		const at = q.orig.findIndex((it) => it.key === q.items[q.index]?.key);
		if (at >= 0) q.orig.splice(at + 1, 0, ...added);
	}
	q.items.splice(q.index + 1, 0, ...added);
	if (q.index < 0) q.index = 0;
}

export function enqueue(q: Queue, tracks: Track[]) {
	q.items.push(...wrap(tracks));
	if (q.index < 0) q.index = 0;
}

export function move(q: Queue, from: number, to: number) {
	const key = q.items[q.index]?.key;
	const [it] = q.items.splice(from, 1);
	q.items.splice(to, 0, it);
	q.index = q.items.findIndex((x) => x.key === key);
}

export function remove(q: Queue, i: number) {
	q.items.splice(i, 1);
	if (i < q.index || q.index >= q.items.length) q.index--;
	if (!q.items.length) q.index = -1;
}

/** Shuffle keeps the current track first; turning it off restores the original order. */
export function setShuffle(q: Queue, on: boolean, rand = Math.random) {
	const cur = q.items[q.index];
	if (on) {
		q.orig = [...q.items];
		const rest = q.items.filter((it) => it.key !== cur?.key);
		for (let i = rest.length - 1; i > 0; i--) {
			const j = Math.floor(rand() * (i + 1));
			[rest[i], rest[j]] = [rest[j], rest[i]];
		}
		q.items = cur ? [cur, ...rest] : rest;
		q.index = cur ? 0 : -1;
	} else if (q.orig) {
		const keys = new Set(q.items.map((it) => it.key));
		const origKeys = new Set(q.orig.map((it) => it.key));
		const kept = q.orig.filter((it) => keys.has(it.key));
		const added = q.items.filter((it) => !origKeys.has(it.key));
		q.items = [...kept, ...added];
		q.index = cur ? q.items.findIndex((it) => it.key === cur.key) : -1;
		q.orig = null;
	}
}
