/** The playback engine interface (the browser engine in web.ts implements it). */
export interface TrackMeta { title: string; artist: string; album: string; gainDb?: number | null; coverId?: string | null }

/** A transport control pressed outside the UI (lock screen, headset, media keys). */
export type MediaKey = { key: 'play' | 'pause' | 'toggle' | 'next' | 'previous' } | { key: 'seek'; ms: number };

/** Increasing token per load request: the engine ignores a load once a newer one was requested. */
let loadToken = 0;
export const nextLoadToken = () => ++loadToken;

export interface Player {
	/** `token` (from nextLoadToken) orders overlapping loads: only the latest one takes effect. */
	load(url: string, startMs?: number, meta?: TrackMeta, token?: number): Promise<void>;
	/** Warm the track that follows (null drops it), so its stream starts faster. */
	preload(url: string | null, gainDb?: number | null): Promise<void>;
	play(): Promise<void>;
	pause(): Promise<void>;
	seek(ms: number): Promise<void>;
	setRate(r: number): Promise<void>;
	setVolume(v: number): Promise<void>;
	/** Current position in ms. */
	position(): Promise<number>;
	/** Current position in ms, read synchronously (the visualizer's clock). */
	now(): number;
	/** Current playback rate (1 = normal; 0 while paused). */
	rateNow(): number;
	/** Whether this browser can play a MIME type (`audio/flac`, ...). */
	canPlay(mime: string): boolean;
	onEnded(cb: () => void): void;
	onTimeUpdate(cb: (ms: number) => void): void;
	/** `code` is the media error code when there is one (4: the format can't be played). */
	onError(cb: (msg: string, code?: number) => void): void;
	/** The stream ran dry while playing (not right after a load or a seek). */
	onStall(cb: () => void): void;
	/** The stream can play (canplay) or plays (playing). */
	onPlaying(cb: () => void): void;
	/** OS media controls (Media Session: lock screen, headset, media keys) report presses here. */
	onMediaKey(cb: (k: MediaKey) => void): void;
	/** Playback stopped by something else (OS audio interruption, headphones unplugged). */
	onPausedExternally(cb: () => void): void;
}
