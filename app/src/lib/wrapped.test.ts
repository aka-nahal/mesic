import { describe, expect, it } from 'vitest';
import { barWidths, listeningTime, minutesQuip, monthsOf, periodLabel, recentYears } from './wrapped';

describe('wrapped', () => {
	const now = new Date(Date.UTC(2026, 2, 15)); // 15 March 2026

	it('names the period', () => {
		expect(periodLabel(2026, null)).toBe('2026');
		expect(periodLabel(2026, 3)).toBe('March 2026');
	});

	it('offers past years and the months that have started', () => {
		expect(recentYears(now, 3)).toEqual([2026, 2025, 2024]);
		expect(monthsOf(2026, now)).toEqual([1, 2, 3]);
		expect(monthsOf(2025, now)).toHaveLength(12);
		expect(monthsOf(2027, now)).toEqual([]);
	});

	it('says minutes or hours', () => {
		expect(listeningTime(1)).toEqual({ value: '1', unit: 'minute' });
		expect(listeningTime(119)).toEqual({ value: '119', unit: 'minutes' });
		expect(listeningTime(150)).toEqual({ value: '3', unit: 'hours' });
		expect(listeningTime(60_000)).toEqual({ value: '1,000', unit: 'hours' });
	});

	it('picks a quip by size', () => {
		expect(minutesQuip(0)).toMatch(/journey/);
		expect(minutesQuip(15)).toMatch(/warm-up/);
		expect(minutesQuip(450)).toBe('That’s 10 albums’ worth, back to back.');
		expect(minutesQuip(2880)).toBe('That’s 2.0 days of non-stop music.');
		expect(minutesQuip(14_400)).toBe('That’s 10 full days. Legendary.');
	});

	it('scales genre bars to the biggest', () => {
		expect(barWidths([200, 100, 1])).toEqual([100, 50, 4]);
		expect(barWidths([0, 0])).toEqual([4, 4]);
		expect(barWidths([])).toEqual([]);
	});
});
