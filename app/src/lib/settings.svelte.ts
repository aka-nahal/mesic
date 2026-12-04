import { load, save } from './store';
import type { Tier } from './types';

const defaults = {
	wifiTier: 'high' as Tier, mobileTier: 'normal' as Tier, crossfadeS: 0, volume: 1,
	/** Keep playing similar songs when the queue ends. */
	autoplay: true,
	/** Output latency of this device (ms, from tap calibration), applied in group sync. */
	latencyMs: 0,
	/** Equalizer preset name (see player/eq.ts) and the 'custom' band gains in dB. */
	eqPreset: 'flat' as string,
	eqCustom: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0] as number[]
};

export const settings = $state(load('mesic.settings', defaults));
export const persistSettings = () => save('mesic.settings', $state.snapshot(settings));

/** Streaming tier for the current connection (Network Information API where available). */
export function streamTier(): Tier {
	const type = (navigator as { connection?: { type?: string } }).connection?.type;
	return type === 'cellular' ? settings.mobileTier : settings.wifiTier;
}
