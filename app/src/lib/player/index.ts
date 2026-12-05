import { api } from '$lib/api';
import { isTauri } from '$lib/platform';
import { desktopPlayer } from './desktop';
import type { Player } from './types';

export type { MediaKey, Player, PlayerCaps, TrackMeta } from './types';
export { nextLoadToken } from './types';
export { EQ_BANDS, EQ_PRESETS, eqGains, type EqPreset } from './eq';

/** Picks the engine for the running platform. */
export async function createPlayer(): Promise<Player> {
	if (!isTauri) {
		const { webPlayer, streamRef } = await import('./web');
		// Expired or refused signature: sign the same track and tier again.
		const resign = async (url: string) => {
			const r = streamRef(url);
			return r ? (await api.streamUrl(r.id, r.tier)).url : null;
		};
		return webPlayer({ audio: new Audio(), resign, session: navigator.mediaSession ?? null, gestures: window });
	}
	const os = await api.platform();
	if (os === 'android' || os === 'ios') return (await import('./mobile')).mobilePlayer();
	return desktopPlayer();
}
