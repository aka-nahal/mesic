// 1:1 port of `mesic_core::sync` (crates/core/src/lib.rs). sync.test.ts checks every function
// against sync-vectors.json, whose expected values were produced by the Rust implementation.
import type { PlayState } from './types';

/** Probes kept for an offset estimate (the lowest-RTT ones). */
export const PROBES_USED = 5;
/** Drift below this is ignored. */
export const DEADBAND_MS = 40;
/** Drift above this is corrected with a seek instead of a rate nudge. */
export const SEEK_THRESHOLD_MS = 500;
export const RATE_MIN = 0.97;
export const RATE_MAX = 1.03;
/** How often clients run `correction`. */
export const CORRECTION_INTERVAL_MS = 2000;
/** How often clients re-run clock sync. */
export const RESYNC_INTERVAL_MS = 30_000;
/** How far in the future the server schedules starts. */
export const SCHEDULE_LEAD_MS = 500;

/** One NTP-style probe: t0 client send, t1 server time, t2 client receive. */
export interface ClockSample { t0: number; t1: number; t2: number }

/** Rust `i64 / 2`: integer division truncating toward zero. */
const half = (n: number) => Math.trunc(n / 2);
export const rtt = (s: ClockSample) => s.t2 - s.t0;
/** server − local, assuming symmetric latency. */
export const sampleOffset = (s: ClockSample) => s.t1 - s.t0 - half(rtt(s));

/** Clock offset (server − local, ms): median offset of the PROBES_USED lowest-RTT samples. */
export function offsetFromSamples(samples: ClockSample[]): number | null {
	// Array.prototype.sort is stable, like Rust's sort_by_key.
	const s = samples.filter((x) => rtt(x) >= 0).sort((a, b) => rtt(a) - rtt(b)).slice(0, PROBES_USED);
	if (!s.length) return null;
	const offs = s.map(sampleOffset).sort((a, b) => a - b);
	const n = offs.length;
	return n % 2 === 1 ? offs[(n - 1) / 2] : half(offs[n / 2 - 1] + offs[n / 2]);
}

export type SyncAction = { kind: 'none' } | { kind: 'rate'; rate: number } | { kind: 'seek'; position_ms: number };

/** Drift correction policy: <40 ms nothing, 40–500 ms rate nudge (clamped 0.97–1.03), >500 ms seek. */
export function correction(localPosMs: number, expectedPosMs: number): SyncAction {
	const drift = localPosMs - expectedPosMs;
	if (Math.abs(drift) < DEADBAND_MS) return { kind: 'none' };
	if (Math.abs(drift) <= SEEK_THRESHOLD_MS) {
		const rate = 1.0 - drift / CORRECTION_INTERVAL_MS;
		return { kind: 'rate', rate: Math.min(RATE_MAX, Math.max(RATE_MIN, rate)) };
	}
	return { kind: 'seek', position_ms: expectedPosMs };
}

/** Position at `nowMs` of playback anchored at (positionMs, anchorMs); holds before a scheduled start. */
export function expectedPosition(state: PlayState, positionMs: number, anchorMs: number, nowMs: number): number {
	return state === 'playing' ? positionMs + Math.max(0, nowMs - anchorMs) : positionMs;
}
