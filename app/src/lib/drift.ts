// Drift-correction decisions for Listen together (pure; group.svelte.ts runs it every 2 s).
import { correction } from './sync';

/** What an engine can do precisely enough for rate nudges. */
export interface EngineCaps {
	/** Position reports are coarse (mobile plugin polling): use seeks only, with a wider threshold. */
	coarsePosition: boolean;
}

/** Seek-only threshold for coarse engines (their position is only good to ~1/4 s). */
export const COARSE_SEEK_THRESHOLD_MS = 250;
/** After a seek the engine needs a moment before its position means anything. */
export const SETTLE_MS = 1500;

export interface DriftState {
	/** Rate currently applied for sync (1 = normal). */
	rate: number;
	/** Skip corrections until this time (ms, local clock). */
	settleUntil: number;
}

export type DriftStep = { setRate?: number; seek?: number; drift: number };

export const initialDrift = (): DriftState => ({ rate: 1, settleUntil: 0 });

/**
 * One correction tick. `local` = engine position, `expected` = where the group is (already
 * including this device's latency offset), `now` = local clock. Mutates `s` and returns what to do.
 */
export function driftStep(s: DriftState, local: number, expected: number, now: number, caps: EngineCaps): DriftStep {
	const drift = local - expected;
	if (now < s.settleUntil) return { drift };
	if (caps.coarsePosition) {
		if (Math.abs(drift) > COARSE_SEEK_THRESHOLD_MS) {
			s.settleUntil = now + SETTLE_MS;
			return { seek: expected, drift };
		}
		return { drift };
	}
	const a = correction(local, expected);
	if (a.kind === 'seek') {
		s.settleUntil = now + SETTLE_MS;
		const step: DriftStep = { seek: a.position_ms, drift };
		if (s.rate !== 1) step.setRate = s.rate = 1;
		return step;
	}
	const rate = a.kind === 'rate' ? a.rate : 1;
	if (rate === s.rate) return { drift };
	s.rate = rate;
	return { setRate: rate, drift };
}
