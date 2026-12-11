import { describe, expect, it } from 'vitest';
import { ApiError } from './apierror';
import { AVATAR_TONES, sharingOff, sinceLabel, timeAgo, tintFor } from './friends';

describe('friends helpers', () => {
	it('formats time ago', () => {
		const now = 1_000_000;
		expect(timeAgo(now - 10, now)).toBe('just now');
		expect(timeAgo(now - 5 * 60, now)).toBe('5 min ago');
		expect(timeAgo(now - 3 * 3600, now)).toBe('3 h ago');
		expect(timeAgo(now - 30 * 3600, now)).toBe('yesterday');
		expect(timeAgo(now - 4 * 86400, now)).toBe('4 days ago');
	});
	it('recognises the opted-out refusal', () => {
		expect(sharingOff(new ApiError(403, 'forbidden', 'x'))).toBe(true);
		expect(sharingOff({ status: 403 })).toBe(true);
		expect(sharingOff(new ApiError(500, 'x', 'x'))).toBe(false);
		expect(sharingOff(null)).toBe(false);
	});
	it('picks a stable tint', () => {
		expect(tintFor('ana')).toBe(tintFor('ana'));
		expect(AVATAR_TONES).toContain(tintFor('bob'));
		expect(sinceLabel(Date.UTC(2026, 2, 15) / 1000)).toBe('March 2026');
	});
});
