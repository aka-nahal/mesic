/** One playback interface; the UI never knows which engine runs. */
export interface TrackMeta { title: string; artist: string; album: string; gainDb?: number | null; coverId?: string | null }

/** A transport control pressed outside the UI (lock screen, headset, media keys). */
export type MediaKey = { key: 'play' | 'pause' | 'toggle' | 'next' | 'previous' } | { key: 'seek'; ms: number };

/** What an engine can really do, so the UI can hide or label the rest. */
export interface PlayerCaps {
	/** Real-time equalizer (setEq). */
	eq: boolean;
	/** Overlapping crossfade between tracks (setCrossfade). */
	crossfade: boolean;
	/** The preloaded next track continues without a gap. */
	gapless: boolean;
	/** setRate works. */
	rate: boolean;
	/** scheduleStart is sample-accurate in the engine (otherwise a JS timer). */
	preciseSchedule: boolean;
}

/** Increasing token per load request: the engine ignores a load once a newer one was requested. */
let loadToken = 0;
export const nextLoadToken = () => ++loadToken;

export interface Player {
	/** `token` (from nextLoadToken) orders overlapping loads: only the latest one takes effect. */
	load(url: string, startMs?: number, meta?: TrackMeta, token?: number): Promise<void>;
	/**
	 * Prepare the track that follows (null drops it). Where `gapless` is supported the engine
	 * switches to it by itself when the current track ends (or crossfades into it) and fires
	 * onEnded at that moment; the following load() of the same URL is then a no-op.
	 */
	preload(url: string | null, gainDb?: number | null): Promise<void>;
	play(): Promise<void>;
	pause(): Promise<void>;
	seek(ms: number): Promise<void>;
	setRate(r: number): Promise<void>;
	setVolume(v: number): Promise<void>;
	/** Crossfade length in seconds (0 = gapless only); no-op without `crossfade`. */
	setCrossfade(seconds: number): Promise<void>;
	/** Gains in dB per EQ_BANDS entry; no-op without `eq`. */
	setEq(gainsDb: number[]): Promise<void>;
	/** Audible position in ms (output latency accounted for on desktop). */
	position(): Promise<number>;
	capabilities(): PlayerCaps;
	onEnded(cb: () => void): void;
	onTimeUpdate(cb: (ms: number) => void): void;
	onError(cb: (msg: string) => void): void;
	/** Start playback when the local clock (Date.now()) reads `atLocalMs` (group play). */
	scheduleStart(atLocalMs: number): void;
	/** Engines that own the OS media controls themselves (browser Media Session) report presses here. */
	onMediaKey?(cb: (k: MediaKey) => void): void;
	/** Playback stopped by something else (OS audio interruption, headphones unplugged). */
	onPausedExternally?(cb: () => void): void;
}

export function scheduleAt(atLocalMs: number, fn: () => void) {
	setTimeout(fn, Math.max(0, atLocalMs - Date.now()));
}
