// Browser engine (web player): one HTMLAudioElement plus the Media Session API.
// - One element for the whole session: browsers (iOS Safari especially) let an element that once
//   started from a tap keep playing later tracks, so auto-advance works on a locked phone. The
//   first tap anywhere "unlocks" it (muted play + pause) so a play() after a network wait is
//   still allowed.
// - Stream URLs are signed and short-lived: when a stream request fails (expired or refused
//   signature) the engine asks for a fresh URL and resumes at the same position, once per load.
// - Preload only warms the next stream (the server builds a missing transcode on the first
//   request).
import { nextLoadToken, type MediaKey, type Player, type TrackMeta } from './types';
import type { Id, Tier } from '../types';

const PREFETCH_BYTES = 256 * 1024;
const SEEK_STEP_S = 10;
/** A 'waiting' this soon after a load or a seek is the stream starting, not a stall. */
export const STALL_GRACE_LOAD_MS = 3000;
export const STALL_GRACE_SEEK_MS = 2000;

/** Track and tier of a signed stream URL (`/api/v1/stream/<id>?tier=<tier>&exp=..&sig=..`). */
export function streamRef(url: string): { id: Id; tier: Tier } | null {
	try {
		const u = new URL(url, 'http://x');
		const m = /\/api\/v1\/stream\/(\d+)$/.exec(u.pathname);
		const tier = u.searchParams.get('tier');
		if (!m || !tier || !['low', 'normal', 'high', 'original'].includes(tier)) return null;
		return { id: Number(m[1]), tier: tier as Tier };
	} catch {
		return null;
	}
}

const ERRORS: Record<number, string> = {
	1: 'Playback was aborted',
	2: 'Network error while streaming',
	3: 'This track could not be decoded',
	4: 'This track could not be loaded'
};

export interface WebPlayerDeps {
	audio: HTMLAudioElement;
	/** A fresh signed URL for the stream `url` points at (null when it can't be signed). */
	resign: (url: string) => Promise<string | null>;
	session?: MediaSession | null;
	/** Where the first user gesture is listened for (window). */
	gestures?: EventTarget | null;
	fetchFn?: typeof fetch;
	/** Clock for the stall grace periods (tests). */
	nowFn?: () => number;
}

export function webPlayer(d: WebPlayerDeps): Player {
	const a = d.audio;
	const session = d.session ?? null;
	const doFetch = d.fetchFn ?? ((...args: Parameters<typeof fetch>) => fetch(...args));
	let ended = () => {};
	let time = (_ms: number) => {};
	let error = (_m: string, _code?: number) => {};
	let pausedExternally = () => {};
	let stall = () => {};
	let ready = () => {};
	const clock = d.nowFn ?? (() => performance.now());
	let loadedAt = -Infinity;
	let seekedAt = -Infinity;
	let latest = 0;
	/** The UI wants this playing (a 'pause' it didn't ask for is external). */
	let want = false;
	/** Between a new src and its metadata (the load algorithm fires 'pause' on its own). */
	let loading = false;
	let retried = false;
	let seekTo: number | null = null;
	let prefetched = '';
	let rate = 1;
	let lastPosState = 0;

	a.preload = 'metadata';

	const applySeek = () => {
		if (seekTo === null || a.readyState < 1) return;
		const s = seekTo;
		seekTo = null;
		try {
			a.currentTime = s / 1000;
		} catch {
			/* not seekable yet */
		}
	};

	const positionState = (force = false) => {
		if (!session?.setPositionState) return;
		const now = Date.now();
		if (!force && now - lastPosState < 5000) return;
		lastPosState = now;
		const duration = a.duration;
		if (!Number.isFinite(duration) || duration <= 0) return;
		try {
			session.setPositionState({ duration, playbackRate: a.playbackRate || 1, position: Math.min(duration, Math.max(0, a.currentTime)) });
		} catch {
			/* inconsistent state while loading */
		}
	};

	a.addEventListener('loadedmetadata', () => {
		loading = false;
		applySeek();
		positionState(true);
	});
	a.addEventListener('playing', () => {
		loading = false;
		retried = false;
		ready();
	});
	a.addEventListener('canplay', () => ready());
	a.addEventListener('waiting', () => {
		if (!want || loading || a.paused) return;
		const t = clock();
		if (t - loadedAt < STALL_GRACE_LOAD_MS || t - seekedAt < STALL_GRACE_SEEK_MS) return;
		stall();
	});
	a.addEventListener('timeupdate', () => {
		time(a.currentTime * 1000);
		positionState();
	});
	a.addEventListener('ended', () => {
		want = false;
		ended();
	});
	a.addEventListener('pause', () => {
		if (!want || loading || a.ended || a.error) return; // ours, a load, the end, or a failure
		// Events are queued: a 'pause' that lands after a newer play() (the gesture unlock's own
		// pause, say) describes a state the element already left.
		if (!a.paused) return;
		want = false;
		if (session) session.playbackState = 'paused';
		pausedExternally();
	});
	a.addEventListener('error', () => void recover());

	/** A failed stream request: sign again and resume where it was (once per load). */
	async function recover() {
		const src = a.currentSrc || a.src;
		const code = a.error?.code ?? 0;
		if (!src || code === 1) return;
		const token = latest;
		if (!retried && streamRef(src)) {
			retried = true;
			const pos = a.currentTime * 1000 || seekTo || 0;
			const resume = want;
			const fresh = await d.resign(src).catch(() => null);
			if (token !== latest) return; // another track was loaded meanwhile
			if (fresh) {
				loading = true;
				seekTo = pos;
				a.src = fresh;
				if (resume) {
					want = true;
					await a.play().catch(() => {});
				}
				return;
			}
		}
		want = false;
		if (session) session.playbackState = 'paused';
		error(ERRORS[code] ?? 'Playback error', code);
	}

	// Unlock the element on the first user gesture (see top of file).
	let unlocked = false;
	const unlock = () => {
		if (unlocked) return;
		unlocked = true;
		d.gestures?.removeEventListener('pointerdown', unlock, true);
		d.gestures?.removeEventListener('keydown', unlock, true);
		if (want || !a.paused) return;
		const muted = a.muted;
		a.muted = true;
		const p = a.play();
		a.pause();
		a.muted = muted;
		p?.catch?.(() => {});
	};
	d.gestures?.addEventListener('pointerdown', unlock, true);
	d.gestures?.addEventListener('keydown', unlock, true);

	const p: Player = {
		async load(url, startMs = 0, meta?: TrackMeta, token = nextLoadToken()) {
			if (token < latest) return; // a newer load was already requested
			latest = token;
			retried = false;
			loading = true;
			loadedAt = clock();
			seekTo = startMs > 0 ? startMs : null;
			a.src = url;
			a.playbackRate = a.defaultPlaybackRate = rate;
			if (session && meta && typeof MediaMetadata !== 'undefined') {
				const art = meta.coverId ? new URL(`/api/v1/covers/${encodeURIComponent(meta.coverId)}?size=512`, location.href).href : null;
				session.metadata = new MediaMetadata({
					title: meta.title,
					artist: meta.artist,
					album: meta.album,
					artwork: art ? [{ src: art, sizes: '512x512' }] : []
				});
			}
		},
		async preload(url) {
			if (!url || url === prefetched) return;
			prefetched = url;
			await doFetch(url, { headers: { Range: `bytes=0-${PREFETCH_BYTES - 1}` } })
				.then((r) => r.arrayBuffer())
				.catch(() => {});
		},
		async play() {
			want = true;
			unlocked = true;
			if (session) session.playbackState = 'playing';
			try {
				await a.play();
			} catch (e) {
				const name = (e as { name?: string })?.name;
				if (name === 'AbortError') return; // replaced by a newer load
				want = false;
				if (session) session.playbackState = 'paused';
				throw new Error(name === 'NotAllowedError' ? 'Tap play to start' : String(e instanceof Error ? e.message : e));
			}
		},
		async pause() {
			want = false;
			a.pause();
			if (session) session.playbackState = 'paused';
		},
		async seek(ms) {
			seekedAt = clock();
			const s = Math.max(0, ms);
			if (a.readyState < 1) seekTo = s;
			else a.currentTime = s / 1000;
			positionState(true);
		},
		async setRate(r) {
			rate = r;
			a.playbackRate = a.defaultPlaybackRate = r;
		},
		async setVolume(v) {
			a.volume = Math.min(1, Math.max(0, v));
		},
		position: async () => a.currentTime * 1000,
		now: () => a.currentTime * 1000,
		rateNow: () => (a.paused ? 0 : a.playbackRate || 1),
		canPlay: (mime) => !!mime && a.canPlayType(mime) !== '',
		onEnded: (cb) => void (ended = cb),
		onTimeUpdate: (cb) => void (time = cb),
		onError: (cb) => void (error = cb),
		onStall: (cb) => void (stall = cb),
		onPlaying: (cb) => void (ready = cb),
		onPausedExternally: (cb) => void (pausedExternally = cb),
		onMediaKey(cb: (k: MediaKey) => void) {
			if (!session) return;
			const set = (action: MediaSessionAction, fn: MediaSessionActionHandler) => {
				try {
					session.setActionHandler(action, fn);
				} catch {
					/* action not supported by this browser */
				}
			};
			set('play', () => cb({ key: 'play' }));
			set('pause', () => cb({ key: 'pause' }));
			set('stop', () => cb({ key: 'pause' }));
			set('nexttrack', () => cb({ key: 'next' }));
			set('previoustrack', () => cb({ key: 'previous' }));
			set('seekto', (e) => e.seekTime !== undefined && cb({ key: 'seek', ms: e.seekTime * 1000 }));
			set('seekbackward', (e) => cb({ key: 'seek', ms: Math.max(0, a.currentTime - (e.seekOffset ?? SEEK_STEP_S)) * 1000 }));
			set('seekforward', (e) => cb({ key: 'seek', ms: (a.currentTime + (e.seekOffset ?? SEEK_STEP_S)) * 1000 }));
		}
	};
	return p;
}
