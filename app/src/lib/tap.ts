// "Tap on the beat" latency calibration (pure part; the screen plays the clicks via WebAudio).

export const CALIBRATION_BPM = 120;
export const BEAT_MS = 60_000 / CALIBRATION_BPM;

export function median(xs: number[]): number | null {
	if (!xs.length) return null;
	const s = [...xs].sort((a, b) => a - b);
	const n = s.length;
	return n % 2 ? s[(n - 1) / 2] : (s[n / 2 - 1] + s[n / 2]) / 2;
}

/**
 * Latency offset from taps: each tap's error against the nearest scheduled beat (positive =
 * heard late), median over taps, rounded to ms. Taps further than a third of a beat from any
 * beat are ignored as misses. Null with fewer than `minTaps` usable taps.
 */
export function tapOffset(beats: number[], taps: number[], minTaps = 4): number | null {
	if (!beats.length) return null;
	const errs: number[] = [];
	for (const t of taps) {
		let best = Infinity;
		for (const b of beats) if (Math.abs(t - b) < Math.abs(best)) best = t - b;
		if (Math.abs(best) <= BEAT_MS / 3) errs.push(best);
	}
	if (errs.length < minTaps) return null;
	return Math.round(median(errs)!);
}

/** Clamp for the per-device latency setting (ms). */
export const LATENCY_MIN = -300;
export const LATENCY_MAX = 500;
export const clampLatency = (ms: number) => Math.round(Math.min(LATENCY_MAX, Math.max(LATENCY_MIN, ms)));
