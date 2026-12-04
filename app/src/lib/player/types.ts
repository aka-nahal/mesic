/** One playback interface; the UI never knows which engine runs. */
export interface TrackMeta { title: string; artist: string; album: string; gainDb?: number | null }

export interface Player {
	load(url: string, startMs?: number, meta?: TrackMeta): Promise<void>;
	play(): Promise<void>;
	pause(): Promise<void>;
	seek(ms: number): Promise<void>;
	setRate(r: number): Promise<void>;
	setVolume(v: number): Promise<void>;
	position(): Promise<number>;
	onEnded(cb: () => void): void;
	onTimeUpdate(cb: (ms: number) => void): void;
	onError(cb: (msg: string) => void): void;
	/** Start playback when the local clock (Date.now()) reads `atLocalMs` (group play). */
	scheduleStart(atLocalMs: number): void;
}

export function scheduleAt(atLocalMs: number, fn: () => void) {
	setTimeout(fn, Math.max(0, atLocalMs - Date.now()));
}
