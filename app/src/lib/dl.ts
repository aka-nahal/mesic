// Pure download helpers (unit-tested in dl.test.ts).
import type { DlItem, Id, LockReason } from './types';

export const LOCK_MESSAGES: Record<LockReason, string> = {
	checkin: 'Connect to the server to unlock downloads',
	revoked: 'This device was signed out or removed. Sign in again to use downloads.',
	disabled: 'Downloads are turned off for your account.'
};

/** Download state of a set of tracks (album / playlist button). */
export function collectionState(ids: Id[], byId: Map<Id, DlItem>): 'none' | 'partial' | 'active' | 'done' {
	if (!ids.length) return 'none';
	const states = ids.map((id) => byId.get(id)?.state);
	if (states.every((s) => s === 'done')) return 'done';
	if (states.some((s) => s === 'queued' || s === 'downloading')) return 'active';
	return states.some((s) => s === 'done') ? 'partial' : 'none';
}

export function fmtBytes(n: number): string {
	if (n < 1024 * 1024) return `${Math.round(n / 1024)} KB`;
	if (n < 1024 ** 3) return `${(n / 1024 ** 2).toFixed(n < 10 * 1024 ** 2 ? 1 : 0)} MB`;
	return `${(n / 1024 ** 3).toFixed(1)} GB`;
}

/** Same rule as the Rust worker: oldest finished downloads go first until the rest fit. */
export function pickEvictions(items: DlItem[], limitBytes: number): DlItem[] {
	const done = items.filter((i) => i.state === 'done');
	let total = done.reduce((s, i) => s + i.bytes, 0);
	const out: DlItem[] = [];
	if (limitBytes <= 0) return out;
	for (const i of [...done].sort((a, b) => (a.done_at ?? 0) - (b.done_at ?? 0) || a.track.id - b.track.id)) {
		if (total <= limitBytes) break;
		total -= i.bytes;
		out.push(i);
	}
	return out;
}
