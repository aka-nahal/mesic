import { api } from '$lib/api';
import type { Player } from './types';
import { streamRef, webPlayer } from './web';

export type { MediaKey, Player, TrackMeta } from './types';
export { nextLoadToken } from './types';

/** The browser engine: one <audio> element plus the Media Session API. */
export function createPlayer(): Player {
	// Expired or refused signature: sign the same track and tier again.
	const resign = async (url: string) => {
		const r = streamRef(url);
		return r ? (await api.streamUrl(r.id, r.tier)).url : null;
	};
	return webPlayer({ audio: new Audio(), resign, session: navigator.mediaSession ?? null, gestures: window });
}
