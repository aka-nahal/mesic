import { beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import type { Track } from './types';

// The controller runs against a fake engine; server calls are stubs.
const calls: string[] = [];
let ended = () => {};
let time = (_ms: number) => {};
let mediaKey = (_k: unknown) => {};
let pausedExternally = () => {};
const loadGate = new Map<string, Promise<void>>();
const engine = {
	load: vi.fn(async (url: string, _start?: number, _meta?: unknown, _token?: number) => {
		calls.push(`load ${url}`);
		await loadGate.get(url);
	}),
	preload: vi.fn(async () => {}),
	play: vi.fn(async () => void calls.push('play')),
	pause: vi.fn(async () => void calls.push('pause')),
	seek: vi.fn(async () => {}),
	setRate: vi.fn(async () => {}),
	setVolume: vi.fn(async () => {}),
	setCrossfade: vi.fn(async () => {}),
	setEq: vi.fn(async () => {}),
	position: vi.fn(async () => 0),
	capabilities: () => ({ eq: false, crossfade: false, gapless: false, rate: true, preciseSchedule: false }),
	onEnded: (cb: () => void) => void (ended = cb),
	onTimeUpdate: (cb: (ms: number) => void) => void (time = cb),
	onError: () => {},
	scheduleStart: () => {},
	// Browser engine extras (Media Session, interruptions).
	onMediaKey: (cb: (k: unknown) => void) => void (mediaKey = cb),
	onPausedExternally: (cb: () => void) => void (pausedExternally = cb)
};
const urlGate = new Map<number, Promise<void>>();
const api = {
	platform: async () => 'linux',
	dlLocalUrl: vi.fn(async (_id: number): Promise<string | null> => null),
	streamUrl: vi.fn(async (id: number) => {
		await urlGate.get(id);
		return { url: `net:${id}`, expires_at: 9e12 };
	}),
	reportPlay: vi.fn(async (_r: unknown) => {})
};

vi.mock('@tauri-apps/api/event', () => ({ listen: async () => () => {} }));
vi.mock('./api', () => ({ api }));
vi.mock('./player', async (orig) => ({ ...(await orig<typeof import('./player')>()), createPlayer: async () => engine }));
vi.mock('./downloads.svelte', () => ({ downloads: { isDone: () => false, lockMessage: null, offline: false } }));
vi.mock('./discovery', () => ({ autoplayAfter: async () => [] }));

const { playback } = await import('./playback.svelte');
const { settings } = await import('./settings.svelte');

const t = (id: number) => ({ id, title: `t${id}`, artist: '', album: '', duration_ms: 200_000, gain_db: null }) as unknown as Track;
const flush = async () => {
	for (let i = 0; i < 20; i++) await Promise.resolve();
};
/** Plays `s` seconds of the loaded track. */
const listen = (s: number) => {
	for (let ms = 0; ms <= s * 1000; ms += 500) time(ms);
};

beforeAll(() => playback.init());
beforeEach(async () => {
	playback.remote = null;
	playback.setSleep(null);
	settings.autoplay = false;
	await playback.playTracks([t(99)]); // settle on something known, then forget the calls
	calls.length = 0;
	vi.clearAllMocks();
	loadGate.clear();
	urlGate.clear();
});

describe('removing from the queue', () => {
	it('removing the only track while it plays stops it and reports the listen', async () => {
		await playback.playTracks([t(1)]);
		listen(10);
		calls.length = 0;
		await playback.remove(0);
		expect(calls).toEqual(['pause']);
		expect(playback.playing).toBe(false);
		expect(playback.current).toBeUndefined();
		expect(api.reportPlay).toHaveBeenCalledTimes(1);
		expect(api.reportPlay.mock.calls[0][0]).toMatchObject({ track_id: 1, skipped: true });
	});

	it('removing the playing last track stops instead of restarting the previous one', async () => {
		await playback.playTracks([t(1), t(2), t(3)], 2);
		listen(40);
		calls.length = 0;
		await playback.remove(2);
		expect(calls).toEqual(['pause']);
		expect(playback.playing).toBe(false);
		expect(api.reportPlay.mock.calls[0][0]).toMatchObject({ track_id: 3, skipped: false });
	});

	it('removing the current track in the middle moves on to the next one', async () => {
		await playback.playTracks([t(1), t(2), t(3)], 1);
		calls.length = 0;
		await playback.remove(1);
		expect(calls).toEqual(['load net:3', 'play']);
		expect(playback.current?.id).toBe(3);
	});
});

describe('overlapping loads', () => {
	it('only the newest load acts, whichever finishes first', async () => {
		await playback.playTracks([t(1), t(2), t(3)]);
		calls.length = 0;
		let releaseB = () => {};
		urlGate.set(2, new Promise((r) => (releaseB = r))); // B: slow network stream URL
		api.dlLocalUrl.mockImplementation(async (id: number) => (id === 3 ? 'local:3' : null)); // C: downloaded
		playback.next();
		playback.next();
		await flush();
		releaseB();
		await flush();
		expect(calls).toEqual(['load local:3', 'play']);
		expect(playback.current?.id).toBe(3);
		api.dlLocalUrl.mockImplementation(async () => null);
	});

	it('passes increasing tokens so the engine can drop a stale open', async () => {
		await playback.playTracks([t(1), t(2), t(3)]);
		let releaseB = () => {};
		loadGate.set('net:2', new Promise((r) => (releaseB = r))); // B's open is slow
		engine.load.mockClear();
		playback.next();
		await flush();
		playback.next();
		await flush();
		releaseB();
		await flush();
		const tokens = engine.load.mock.calls.map((c) => c[3] as number);
		expect(engine.load.mock.calls.map((c) => c[0])).toEqual(['net:2', 'net:3']);
		expect(tokens[1]).toBeGreaterThan(tokens[0]);
		expect(playback.current?.id).toBe(3);
	});
});

describe('end of the queue', () => {
	it('Next on the last track (autoplay off) stops, with a single report', async () => {
		await playback.playTracks([t(1)]);
		listen(10);
		calls.length = 0;
		playback.next();
		await flush();
		expect(calls).toEqual(['pause']);
		expect(playback.playing).toBe(false);
		expect(api.reportPlay).toHaveBeenCalledTimes(1);
	});

	it('after a natural end, added tracks load and Play plays them', async () => {
		await playback.playTracks([t(1)]);
		listen(5);
		ended();
		await flush();
		expect(playback.playing).toBe(false);
		calls.length = 0;
		await playback.enqueue([t(7)]);
		expect(calls).toEqual(['load net:7']);
		expect(playback.current?.id).toBe(7);
		await playback.toggle();
		expect(calls).toEqual(['load net:7', 'play']);
		expect(playback.playing).toBe(true);
	});

	it('play next after the end also loads the new track', async () => {
		await playback.playTracks([t(1), t(2)], 1);
		ended();
		await flush();
		calls.length = 0;
		await playback.playNext([t(8)]);
		expect(calls).toEqual(['load net:8']);
		expect(playback.current?.id).toBe(8);
	});
});

describe('sleep timer', () => {
	const remote = (sleep?: () => void) => ({
		track: t(5), playing: true, positionMs: 0, label: 'Group session X',
		toggle: vi.fn(), next: vi.fn(), prev: vi.fn(), seek: vi.fn(), playTracks: vi.fn(), sleep
	});

	it('in a group session it silences this device only, never the shared session', () => {
		vi.useFakeTimers();
		const r = remote(vi.fn());
		playback.remote = r;
		playback.setSleep(15);
		vi.advanceTimersByTime(15 * 60_000);
		vi.useRealTimers();
		expect(r.sleep).toHaveBeenCalledTimes(1);
		expect(r.toggle).not.toHaveBeenCalled();
	});

	it('while another Connect device plays it does nothing (and is offered as unavailable)', () => {
		vi.useFakeTimers();
		const r = remote();
		playback.remote = r;
		expect(playback.sleepAvailable).toBe(false);
		playback.setSleep(15);
		vi.advanceTimersByTime(15 * 60_000);
		vi.useRealTimers();
		expect(r.toggle).not.toHaveBeenCalled();
	});

	it('pauses local playback', async () => {
		await playback.playTracks([t(1)]);
		calls.length = 0;
		vi.useFakeTimers();
		playback.setSleep(1);
		vi.advanceTimersByTime(60_000);
		vi.useRealTimers();
		await flush();
		expect(calls).toEqual(['pause']);
		expect(playback.playing).toBe(false);
	});
});

describe('browser engine hooks', () => {
	it('lock-screen controls drive the queue', async () => {
		await playback.playTracks([t(1), t(2)]);
		calls.length = 0;
		mediaKey({ key: 'next' });
		await flush();
		expect(calls).toEqual(['load net:2', 'play']);
		mediaKey({ key: 'pause' });
		await flush();
		expect(playback.playing).toBe(false);
		mediaKey({ key: 'seek', ms: 42_000 });
		await flush();
		expect(engine.seek).toHaveBeenCalledWith(42_000);
		mediaKey({ key: 'play' });
		await flush();
		expect(playback.playing).toBe(true);
	});

	it('an interruption shows as paused and Play resumes', async () => {
		await playback.playTracks([t(1)]);
		pausedExternally();
		expect(playback.playing).toBe(false);
		calls.length = 0;
		await playback.toggle();
		expect(calls).toEqual(['play']);
	});

	it('advances at the end with the stream URL fetched ahead (no request at the switch)', async () => {
		await playback.playTracks([t(1), t(2)]);
		time(185_000); // < 20 s left: the next URL is fetched now
		await flush();
		expect(api.streamUrl).toHaveBeenCalledWith(2, expect.anything());
		api.streamUrl.mockClear();
		calls.length = 0;
		ended();
		await flush();
		expect(calls).toEqual(['load net:2', 'play']);
		expect(api.streamUrl).not.toHaveBeenCalled();
	});
});
