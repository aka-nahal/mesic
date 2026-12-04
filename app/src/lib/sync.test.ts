import { describe, expect, it } from 'vitest';
import * as S from './sync';
import { COARSE_SEEK_THRESHOLD_MS, driftStep, initialDrift, SETTLE_MS } from './drift';
import { BEAT_MS, median, tapOffset } from './tap';
import { allow, displayQueue, fairIndex, presetOf, presetPermissions, queueRoom, skipMode, votesNeeded } from './groupqueue';
import type { GroupMember, PlayState, QueueItem } from './types';
// Inputs and the outputs of the Rust implementation (mesic_core::sync), produced by running a small
// generator against crates/core: same input → same output here proves the port is 1:1.
import vectors from './sync-vectors.json';

describe('sync math parity with crates/core', () => {
	it('constants', () => {
		expect(vectors.constants).toEqual({
			PROBES_USED: S.PROBES_USED, DEADBAND_MS: S.DEADBAND_MS, SEEK_THRESHOLD_MS: S.SEEK_THRESHOLD_MS,
			RATE_MIN: S.RATE_MIN, RATE_MAX: S.RATE_MAX, CORRECTION_INTERVAL_MS: S.CORRECTION_INTERVAL_MS,
			RESYNC_INTERVAL_MS: S.RESYNC_INTERVAL_MS, SCHEDULE_LEAD_MS: S.SCHEDULE_LEAD_MS
		});
	});
	it(`offset_from_samples (${vectors.offset_from_samples.length} cases)`, () => {
		for (const c of vectors.offset_from_samples) {
			const samples = (c.samples as number[][]).map(([t0, t1, t2]) => ({ t0, t1, t2 }));
			expect(S.offsetFromSamples(samples), JSON.stringify(c.samples)).toBe(c.offset);
		}
	});
	it(`correction (${vectors.correction.length} cases)`, () => {
		for (const c of vectors.correction) expect(S.correction(c.local, c.expected), `${c.local} vs ${c.expected}`).toEqual(c.action);
	});
	it(`expected_position (${vectors.expected_position.length} cases)`, () => {
		for (const c of vectors.expected_position)
			expect(S.expectedPosition(c.state as PlayState, c.position, c.anchor, c.now)).toBe(c.expected);
	});
});

describe('drift correction loop', () => {
	// Engine drifting: positions sampled every 2 s against the group's expected position.
	it('nudges, settles back to 1.0, and seeks on big jumps', () => {
		const s = initialDrift();
		const caps = { coarsePosition: false };
		// [now, engine position, expected position]
		const seq = [
			[0, 10_000, 10_010], // 10 ms: nothing
			[2000, 12_100, 12_000], // 100 ms ahead: slow down (1 - 100/2000 clamped to 0.97)
			[4000, 14_030, 14_000], // back inside the deadband: normal rate
			[6000, 16_020, 16_000], // still fine: no call at all
			[8000, 17_700, 18_000], // 300 ms behind: speed up (clamped to 1.03)
			[10_000, 19_900, 20_000], // 100 ms behind: same clamped rate, no call
			[12_000, 21_960, 22_000], // 40 ms behind: gentle nudge 1.02
			[14_000, 25_000, 24_000], // 1 s off: seek, rate reset
			[15_000, 25_900, 25_000], // settling after the seek: ignored
			[16_000, 26_010, 26_000] // fine again
		];
		const out = seq.map(([now, local, expected]) => {
			const st = driftStep(s, local, expected, now, caps);
			return [st.setRate ?? '-', st.seek ?? '-'];
		});
		expect(out).toEqual([
			['-', '-'],
			[0.97, '-'],
			[1, '-'],
			['-', '-'],
			[1.03, '-'],
			['-', '-'],
			[1.02, '-'],
			[1, 24_000],
			['-', '-'],
			['-', '-']
		]);
		expect(s.rate).toBe(1);
	});

	it('coarse engines only seek, with a wider threshold', () => {
		const s = initialDrift();
		const caps = { coarsePosition: true };
		expect(driftStep(s, 1_200, 1_000, 0, caps)).toEqual({ drift: 200 });
		expect(driftStep(s, 1_000 + COARSE_SEEK_THRESHOLD_MS + 1, 1_000, 2000, caps)).toEqual({ seek: 1_000, drift: COARSE_SEEK_THRESHOLD_MS + 1 });
		expect(driftStep(s, 0, 9_000, 2000 + SETTLE_MS - 1, caps)).toEqual({ drift: -9_000 });
		expect(driftStep(s, 0, 9_000, 2000 + SETTLE_MS, caps).seek).toBe(9_000);
		expect(s.rate).toBe(1);
	});
});

describe('tap calibration', () => {
	const beats = Array.from({ length: 16 }, (_, i) => 1000 + i * BEAT_MS);
	it('median', () => {
		expect(median([])).toBeNull();
		expect(median([3, 1, 2])).toBe(2);
		expect(median([4, 1, 3, 2])).toBe(2.5);
	});
	it('offset is the median tap error, misses ignored', () => {
		const taps = [beats[2] + 80, beats[3] + 95, beats[4] + 90, beats[5] + 300 /* miss: closer to nothing */, beats[6] + 100, beats[7] + 85, beats[9] - 400];
		// errors 80, 95, 90, 100, 85 and +100 (beat 9 − 400 is beat 8 + 100); beat 5 + 300 is 200 ms
		// from any beat (> a third of a beat) and ignored. Median of six = (90 + 95) / 2 → 93.
		expect(tapOffset(beats, taps)).toBe(93);
		expect(tapOffset(beats, [beats[1] - 20, beats[2] - 30, beats[3] - 25, beats[4] - 40])).toBe(-27); // median −27.5, rounded
		expect(tapOffset(beats, [beats[1]])).toBeNull();
		expect(tapOffset([], [1, 2, 3, 4])).toBeNull();
	});
});

describe('group queue', () => {
	const m = (id: string, extra: Partial<GroupMember> = {}): GroupMember => ({ id, name: id.toUpperCase(), user_id: 1, is_host: false, is_guest: false, joined_at: 0, connected: true, ...extra });
	const item = (by: string, n: number): QueueItem => ({ item_id: `${by}${n}`, track_id: n, added_by: by, added_by_name: by.toUpperCase(), votes: 0, duration_ms: 1000 });

	it('fair index matches the server round robin', () => {
		const q: QueueItem[] = [];
		for (const [by, n] of [['a', 0], ['a', 1], ['a', 2], ['b', 0], ['c', 0], ['b', 1]] as const) q.splice(fairIndex(q, by), 0, item(by, n));
		expect(q.map((i) => i.item_id)).toEqual(['a0', 'b0', 'c0', 'a1', 'b1', 'a2']);
	});

	it('fair display: rounds, dividers, ownership and rights', () => {
		const q = ['a0', 'b0', 'c0', 'a1', 'b1', 'a2'].map((id) => item(id[0], Number(id[1])));
		const perms = presetPermissions('democratic');
		const rows = displayQueue(q, m('b'), perms);
		expect(rows.map((r) => r.round)).toEqual([1, 1, 1, 2, 2, 3]);
		expect(rows.map((r) => r.newRound)).toEqual([false, false, false, true, false, true]);
		expect(rows.map((r) => r.mine)).toEqual([false, true, false, false, true, false]);
		expect(rows.map((r) => r.remove)).toEqual(['vote', 'direct', 'vote', 'vote', 'direct', 'vote']);
		const host = displayQueue(q, m('a', { is_host: true }), presetPermissions('host_controls'));
		expect(host.every((r) => r.move === 'direct')).toBe(true);
		const guest = displayQueue(q, m('g', { is_guest: true, user_id: null }), presetPermissions('democratic'));
		expect(guest.every((r) => r.move === null && r.remove === null)).toBe(true);
		const party = displayQueue(q, m('g', { is_guest: true, user_id: null }), presetPermissions('party'));
		expect(party.every((r) => r.move === 'direct')).toBe(true);
		expect(displayQueue(q, m('b'), { ...perms, fair_queue: false }).some((r) => r.newRound)).toBe(false);
	});

	it('permission helpers', () => {
		const p = presetPermissions('host_controls');
		expect(presetOf(p)).toBe('host_controls');
		expect(presetOf({ ...p, max_queued_per_member: 7 })).toBeNull();
		expect(skipMode(m('x'), p)).toBeNull();
		expect(skipMode(m('x'), presetPermissions('democratic'))).toBe('vote');
		expect(skipMode(m('x', { is_host: true }), p)).toBe('direct');
		expect(allow(m('g', { is_guest: true }), 'everyone', p, true)).toBe('direct');
		expect(votesNeeded(1)).toBe(1);
		expect(votesNeeded(4)).toBe(3);
		expect(votesNeeded(5)).toBe(3);
		const q = [item('x', 1), item('x', 2)];
		expect(queueRoom(q, m('x'), p)).toBe(3);
		expect(queueRoom(q, m('x', { is_host: true }), p)).toBeNull();
	});
});

describe('connect update throttle', () => {
	it('sends at once, then at most once per window with the last change', async () => {
		const { vi } = await import('vitest');
		const { throttle } = await import('./throttle');
		vi.useFakeTimers();
		let n = 0;
		const t = throttle(() => n++, 500);
		t();
		expect(n).toBe(1);
		t();
		t();
		t();
		expect(n).toBe(1);
		vi.advanceTimersByTime(499);
		expect(n).toBe(1);
		vi.advanceTimersByTime(1);
		expect(n).toBe(2);
		vi.advanceTimersByTime(1000);
		expect(n).toBe(2);
		t();
		expect(n).toBe(3);
		vi.useRealTimers();
	});
});
