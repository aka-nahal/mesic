import { load, save } from './store';
import type { Tier } from './types';

const defaults = { wifiTier: 'high' as Tier, mobileTier: 'normal' as Tier, downloadTier: 'normal' as Tier, crossfadeS: 0, volume: 1 };

export const settings = $state(load('mesic.settings', defaults));
export const persistSettings = () => save('mesic.settings', $state.snapshot(settings));

/** Streaming tier for the current connection (Network Information API where available). */
export function streamTier(): Tier {
	const type = (navigator as { connection?: { type?: string } }).connection?.type;
	return type === 'cellular' ? settings.mobileTier : settings.wifiTier;
}
