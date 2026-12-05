import { restOr } from './rest';
import { load, save } from './store';
import type { Tier } from './types';

const defaults = {
	wifiTier: 'high' as Tier, mobileTier: 'normal' as Tier, crossfadeS: 0, volume: 1,
	/** Keep playing similar songs when the queue ends. */
	autoplay: true,
	/** The user flipped the autoplay toggle; until then the server's default applies. */
	autoplaySet: false,
	/** Output latency of this device (ms, from tap calibration), applied in group sync. */
	latencyMs: 0,
	/** Equalizer preset name (see player/eq.ts) and the 'custom' band gains in dB. */
	eqPreset: 'flat' as string,
	eqCustom: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0] as number[],
	/** First-run quick setup was shown (or skipped) on this device; signed-in upgrades count as done. */
	onboarded: false
};

export const settings = $state(load('mesic.settings', defaults));
export const persistSettings = () => save('mesic.settings', $state.snapshot(settings));

/** Streaming tier for the current connection (Network Information API where available). */
export function streamTier(): Tier {
	const type = (navigator as { connection?: { type?: string } }).connection?.type;
	return type === 'cellular' ? settings.mobileTier : settings.wifiTier;
}

/** Server-wide defaults (GET /recommend/settings); a choice the user made wins. */
export function applyServerDefaults(r: { autoplay_default?: unknown } | null) {
	if (r && typeof r.autoplay_default === 'boolean' && !settings.autoplaySet) settings.autoplay = r.autoplay_default;
}
export const loadServerDefaults = () =>
	restOr<{ autoplay_default?: unknown } | null>(null, 'GET', 'recommend/settings').then(applyServerDefaults).catch(() => {});
