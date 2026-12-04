import { describe, expect, it } from 'vitest';
import { EQ_BANDS, EQ_PRESETS, eqGains } from './eq';
import { PRELOAD_LEAD_MS, preloadKey } from './gapless';

describe('eqGains', () => {
	it('returns a copy of the preset with one gain per band', () => {
		for (const name of Object.keys(EQ_PRESETS)) {
			const g = eqGains(name);
			expect(g).toHaveLength(EQ_BANDS.length);
			g[0] = 99;
			expect(eqGains(name)[0]).not.toBe(99);
		}
		expect(eqGains('flat').every((v) => v === 0)).toBe(true);
	});
	it('sanitizes custom gains', () => {
		expect(eqGains('custom', [3, -20, 20, Number.NaN])).toEqual([3, -12, 12, 0, 0, 0, 0, 0, 0, 0]);
		expect(eqGains('nope', [1])).toEqual([1, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
	});
});

describe('preloadKey', () => {
	const base = { index: 2, durationMs: 200_000, positionMs: 0, next: { id: 7 }, crossfadeS: 0, stopAfterTrack: false };
	it('waits until the end is near', () => {
		expect(preloadKey(base)).toBe('');
		expect(preloadKey({ ...base, positionMs: 200_000 - PRELOAD_LEAD_MS + 1 })).toBe('2:7');
	});
	it('starts earlier by the crossfade length', () => {
		const pos = 200_000 - PRELOAD_LEAD_MS - 5_000;
		expect(preloadKey({ ...base, positionMs: pos })).toBe('');
		expect(preloadKey({ ...base, positionMs: pos, crossfadeS: 6 })).toBe('2:7');
	});
	it('preloads nothing without a next track or before a sleep stop', () => {
		const near = { ...base, positionMs: 199_000 };
		expect(preloadKey({ ...near, next: undefined })).toBe('');
		expect(preloadKey({ ...near, stopAfterTrack: true })).toBe('');
	});
	it('changes key when the queue position changes', () => {
		const near = { ...base, positionMs: 199_000 };
		expect(preloadKey(near)).not.toBe(preloadKey({ ...near, index: 3 }));
	});
});
