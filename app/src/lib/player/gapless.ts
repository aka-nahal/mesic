// When to hand the next track to the engine for gapless playback / crossfade.

/** Lead time before the end of the current track (plus the crossfade length). */
export const PRELOAD_LEAD_MS = 20_000;

export interface PreloadInput {
	/** Queue index of the current track. */
	index: number;
	durationMs: number;
	positionMs: number;
	/** Track that plays after the current one (repeat-one: the same track), if any. */
	next?: { id: string | number };
	crossfadeS: number;
	/** Sleep timer set to "end of track": nothing should follow. */
	stopAfterTrack: boolean;
}

/** Identifies the track to preload now, or '' for none. A change means (re)preload or drop. */
export function preloadKey(p: PreloadInput): string {
	if (!p.next || p.stopAfterTrack || p.index < 0) return '';
	const left = p.durationMs - p.positionMs;
	return left < PRELOAD_LEAD_MS + p.crossfadeS * 1000 ? `${p.index}:${p.next.id}` : '';
}
