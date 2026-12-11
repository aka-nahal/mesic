// Wrapped: the period picker and the words around the numbers (same copy as the Mesic app).

export const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'] as const;

/** "2026" or "March 2026". */
export const periodLabel = (year: number, month: number | null) => (month ? `${MONTHS[month - 1]} ${year}` : `${year}`);

/** The last `n` years, newest first (Wrapped periods are in UTC like the server). */
export const recentYears = (now = new Date(), n = 6) => Array.from({ length: n }, (_, i) => now.getUTCFullYear() - i);

/** Months of `year` that have started (later months of the current year are not offered). */
export function monthsOf(year: number, now = new Date()): number[] {
	const last = year < now.getUTCFullYear() ? 12 : year === now.getUTCFullYear() ? now.getUTCMonth() + 1 : 0;
	return Array.from({ length: last }, (_, i) => i + 1);
}

/** "14 minutes", "3 hours", "52 hours" (whole hours from 2 h up). */
export function listeningTime(minutes: number): { value: string; unit: string } {
	if (minutes < 120) return { value: minutes.toLocaleString('en-GB'), unit: minutes === 1 ? 'minute' : 'minutes' };
	return { value: Math.round(minutes / 60).toLocaleString('en-GB'), unit: 'hours' };
}

/** A playful comparison for the minutes card. */
export function minutesQuip(minutes: number): string {
	if (minutes <= 0) return 'Every journey starts with one song.';
	if (minutes < 60) return 'A warm-up. The best is yet to come.';
	if (minutes < 600) return `That’s ${Math.round(minutes / 45)} albums’ worth, back to back.`;
	if (minutes < 6000) return `That’s ${(minutes / 60 / 24).toFixed(1)} days of non-stop music.`;
	return `That’s ${Math.round(minutes / 60 / 24)} full days. Legendary.`;
}

/** Bar widths for top genres: a share of the biggest, never thinner than `min` percent. */
export function barWidths(minutes: number[], min = 4): number[] {
	const max = Math.max(0, ...minutes);
	if (max <= 0) return minutes.map(() => min);
	return minutes.map((m) => Math.max(min, Math.round((m / max) * 1000) / 10));
}

export const fmtCount = (n: number) => n.toLocaleString('en-GB');
