import { api } from '$lib/api';
import { desktopPlayer } from './desktop';
import type { Player } from './types';

export type { Player, PlayerCaps, TrackMeta } from './types';
export { nextLoadToken } from './types';
export { EQ_BANDS, EQ_PRESETS, eqGains, type EqPreset } from './eq';

/** Picks the engine for the running platform. */
export async function createPlayer(): Promise<Player> {
	const os = await api.platform();
	if (os === 'android' || os === 'ios') return (await import('./mobile')).mobilePlayer();
	return desktopPlayer();
}
