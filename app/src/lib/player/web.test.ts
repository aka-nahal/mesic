import { beforeEach, describe, expect, it, vi } from 'vitest';
import { streamRef, webPlayer } from './web';
import type { MediaKey, Player } from './types';

/** Just enough of HTMLAudioElement for the engine. */
class FakeAudio extends EventTarget {
	src = '';
	currentTime = 0;
	readyState = 0;
	paused = true;
	ended = false;
	error: { code: number } | null = null;
	muted = false;
	volume = 1;
	playbackRate = 1;
	defaultPlaybackRate = 1;
	duration = 200;
	preload = '';
	canPlayType = (m: string) => (m === 'audio/flac' ? 'probably' : '');
	get currentSrc() {
		return this.src;
	}
	play = vi.fn(async () => {
		this.paused = false;
		this.fire('play');
	});
	pause = vi.fn(() => {
		if (this.paused) return;
		this.paused = true;
		this.fire('pause');
	});
	fire(type: string) {
		this.dispatchEvent(new Event(type));
	}
	/** Metadata arrived for the current src. */
	ready() {
		this.error = null;
		this.readyState = 1;
		this.fire('loadedmetadata');
	}
}

const URL1 = 'https://m.test/api/v1/stream/7?tier=high&exp=1&sig=old';
const URL2 = 'https://m.test/api/v1/stream/7?tier=high&exp=2&sig=new';
const flush = async () => {
	for (let i = 0; i < 10; i++) await Promise.resolve();
};

let audio: FakeAudio;
let resign: ReturnType<typeof vi.fn>;
let p: Player;
let session: { metadata: unknown; playbackState: string; handlers: Map<string, (d: object) => void>; setActionHandler: (a: string, f: (d: object) => void) => void; setPositionState: ReturnType<typeof vi.fn> };
const gestures = new EventTarget();

beforeEach(() => {
	audio = new FakeAudio();
	resign = vi.fn(async () => URL2);
	const handlers = new Map<string, (d: object) => void>();
	session = { metadata: null, playbackState: 'none', handlers, setActionHandler: (a, f) => handlers.set(a, f), setPositionState: vi.fn() };
	p = webPlayer({ audio: audio as unknown as HTMLAudioElement, resign, session: session as unknown as MediaSession, gestures });
});

describe('web engine', () => {
	it('parses signed stream URLs', () => {
		expect(streamRef(URL1)).toEqual({ id: 7, tier: 'high' });
		expect(streamRef('/api/v1/stream/12?tier=low&exp=1&sig=x')).toEqual({ id: 12, tier: 'low' });
		expect(streamRef('http://127.0.0.1:1/abc/7.m4a')).toBeNull();
		expect(streamRef('/api/v1/stream/1?tier=weird')).toBeNull();
	});

	it('loads, seeks once metadata is there, plays and reports time and the end', async () => {
		const times: number[] = [];
		const ended = vi.fn();
		p.onTimeUpdate((ms) => times.push(ms));
		p.onEnded(ended);
		await p.load(URL1, 30_000, { title: 't', artist: 'a', album: 'b' }, 100);
		expect(audio.src).toBe(URL1);
		expect(audio.currentTime).toBe(0);
		audio.ready();
		expect(audio.currentTime).toBe(30);
		await p.play();
		expect(audio.play).toHaveBeenCalled();
		expect(session.playbackState).toBe('playing');
		audio.currentTime = 31;
		audio.fire('timeupdate');
		expect(times).toEqual([31_000]);
		audio.ended = true;
		audio.fire('pause');
		audio.fire('ended');
		expect(ended).toHaveBeenCalledTimes(1);
	});

	it('ignores a load older than the newest one', async () => {
		await p.load(URL1, 0, undefined, 200);
		await p.load(URL2, 0, undefined, 199);
		expect(audio.src).toBe(URL1);
	});

	it('re-signs a failed stream once and resumes at the same position', async () => {
		const err = vi.fn();
		p.onError(err);
		await p.load(URL1, 0, undefined, 300);
		audio.ready();
		await p.play();
		audio.currentTime = 95;
		audio.error = { code: 2 }; // e.g. 403 on a range request after the signature expired
		audio.fire('pause');
		audio.fire('error');
		await flush();
		expect(resign).toHaveBeenCalledWith(URL1);
		expect(audio.src).toBe(URL2);
		audio.currentTime = 0;
		audio.ready();
		expect(audio.currentTime).toBe(95);
		expect(audio.play).toHaveBeenCalledTimes(2);
		expect(err).not.toHaveBeenCalled();
		// Failing again before it played: reported, no endless loop.
		audio.error = { code: 2 };
		audio.fire('error');
		await flush();
		expect(resign).toHaveBeenCalledTimes(1);
		expect(err).toHaveBeenCalledWith('Network error while streaming', 2);
	});

	it('reports pauses it did not ask for (interruptions), not its own', async () => {
		const ext = vi.fn();
		p.onPausedExternally!(ext);
		await p.load(URL1, 0, undefined, 400);
		audio.ready();
		await p.play();
		await p.pause();
		expect(ext).not.toHaveBeenCalled();
		await p.play();
		audio.pause(); // the OS stopped it
		expect(ext).toHaveBeenCalledTimes(1);
	});

	it('wires the Media Session: metadata and lock-screen controls', async () => {
		const keys: MediaKey[] = [];
		p.onMediaKey!((k) => keys.push(k));
		for (const a of ['play', 'pause', 'nexttrack', 'previoustrack']) session.handlers.get(a)!({});
		session.handlers.get('seekto')!({ seekTime: 42 });
		audio.currentTime = 50;
		session.handlers.get('seekbackward')!({});
		expect(keys).toEqual([{ key: 'play' }, { key: 'pause' }, { key: 'next' }, { key: 'previous' }, { key: 'seek', ms: 42_000 }, { key: 'seek', ms: 40_000 }]);
	});

	it('unlocks the element on the first gesture without starting anything', async () => {
		gestures.dispatchEvent(new Event('pointerdown'));
		expect(audio.play).toHaveBeenCalledTimes(1);
		expect(audio.paused).toBe(true);
		expect(audio.muted).toBe(false);
		gestures.dispatchEvent(new Event('pointerdown'));
		expect(audio.play).toHaveBeenCalledTimes(1);
	});

	it("ignores the unlock's late 'pause' once playback has started", async () => {
		const ext = vi.fn();
		p.onPausedExternally!(ext);
		await p.load(URL1, 0, undefined, 600);
		audio.ready();
		gestures.dispatchEvent(new Event('pointerdown'));
		await p.play();
		// The unlock's queued 'pause' event arrives now, while the element is playing.
		audio.fire('pause');
		expect(ext).not.toHaveBeenCalled();
		expect(session.playbackState).toBe('playing');
		// A real external pause still counts.
		audio.pause();
		expect(ext).toHaveBeenCalledTimes(1);
	});

	it('reads the clock synchronously and asks the element about formats', async () => {
		await p.load(URL1, 0, undefined, 500);
		audio.ready();
		audio.currentTime = 12.5;
		expect(p.now()).toBe(12_500);
		expect(p.rateNow()).toBe(0);
		await p.play();
		expect(p.rateNow()).toBe(1);
		expect(p.canPlay('audio/flac')).toBe(true);
		expect(p.canPlay('audio/x-ape')).toBe(false);
		expect(p.canPlay('')).toBe(false);
	});

	it('reports stalls while playing, except right after a load or a seek', async () => {
		let now = 0;
		const a2 = new FakeAudio();
		const p2 = webPlayer({ audio: a2 as unknown as HTMLAudioElement, resign, nowFn: () => now });
		const stall = vi.fn();
		const ready = vi.fn();
		p2.onStall(stall);
		p2.onPlaying(ready);
		await p2.load(URL1, 0, undefined, 600);
		a2.ready();
		await p2.play();
		a2.fire('playing');
		expect(ready).toHaveBeenCalledTimes(1);
		now = 1000;
		a2.fire('waiting'); // the stream is starting
		expect(stall).not.toHaveBeenCalled();
		now = 5000;
		a2.fire('waiting');
		expect(stall).toHaveBeenCalledTimes(1);
		await p2.seek(60_000);
		now = 6000;
		a2.fire('waiting'); // seeking
		expect(stall).toHaveBeenCalledTimes(1);
		await p2.pause();
		now = 9000;
		a2.fire('waiting'); // not playing
		expect(stall).toHaveBeenCalledTimes(1);
	});
});
