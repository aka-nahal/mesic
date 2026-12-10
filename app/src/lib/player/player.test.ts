import { describe, expect, it } from 'vitest';
import { PRELOAD_LEAD_MS, preloadKey } from './gapless';

describe('preloadKey', () => {
	const base = { index: 2, durationMs: 200_000, positionMs: 0, next: { id: 7 }, stopAfterTrack: false };
	it('waits until the end is near', () => {
		expect(preloadKey(base)).toBe('');
		expect(preloadKey({ ...base, positionMs: 200_000 - PRELOAD_LEAD_MS + 1 })).toBe('2:7');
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
