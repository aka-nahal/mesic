// The full-screen player (components/fullscreen/Stage.svelte): a shallow history entry
// (`page.state.stage`, Back leaves), the browser's own full screen where allowed (not on iPhone:
// the stage then simply covers the page), and a screen wake lock while it plays.
import { pushState } from '$app/navigation';
import { page } from '$app/state';
import { playback } from './playback.svelte';

export const fullscreen = $state({
	on: false,
	/** Lyrics focus (L). */
	lyrics: false,
	/** Up next panel (Q). */
	upNext: false
});

/** "Use the whole screen" (Settings → Appearance), stored with the visualizer settings. */
export function visualizerOsFullscreen(): boolean {
	try {
		const v = JSON.parse(localStorage.getItem('mesic.visualizer') ?? '{}') as { osFullscreen?: unknown };
		return v.osFullscreen !== false;
	} catch {
		return true;
	}
}

/** We asked the browser for full screen (so leaving it is ours to undo). */
let ownsBrowserFullscreen = false;
/** Exits we cause ourselves, so their fullscreenchange/popstate don't count twice. */
let exiting = false;
/** What had focus when the stage opened: it gets it back when the stage closes. */
let opener: HTMLElement | null = null;

function restoreFocus() {
	const el = opener;
	opener = null;
	// After the stage has gone (and the shell is no longer inert).
	requestAnimationFrame(() => requestAnimationFrame(() => {
		if (el?.isConnected && !el.closest('[inert]')) el.focus({ preventScroll: true });
	}));
}

/** Open the stage. Call it from a user gesture (browsers require one for full screen). */
export function enterFullscreen(opts: { lyrics?: boolean } = {}) {
	if (!playback.current) return;
	fullscreen.lyrics = !!opts.lyrics;
	fullscreen.upNext = false;
	if (fullscreen.on) return;
	const a = document.activeElement;
	opener = a instanceof HTMLElement && a !== document.body ? a : null;
	fullscreen.on = true;
	document.documentElement.dataset.stage = '';
	if (!page.state.stage) pushState('', { ...page.state, stage: true });
	if (visualizerOsFullscreen() && document.fullscreenEnabled && !document.fullscreenElement) {
		document.documentElement
			.requestFullscreen({ navigationUI: 'hide' })
			.then(() => (ownsBrowserFullscreen = true))
			.catch(() => {});
	}
	syncWakeLock();
}

/** Leave the stage (and the browser's full screen when we entered it). */
export function exitFullscreen() {
	if (!fullscreen.on) return;
	exiting = true;
	fullscreen.on = false;
	fullscreen.lyrics = fullscreen.upNext = false;
	delete document.documentElement.dataset.stage;
	if (ownsBrowserFullscreen && document.fullscreenElement) document.exitFullscreen().catch(() => {});
	ownsBrowserFullscreen = false;
	if (page.state.stage) history.back();
	syncWakeLock();
	restoreFocus();
	setTimeout(() => (exiting = false), 300);
}

export const toggleFullscreen = () => (fullscreen.on ? exitFullscreen() : enterFullscreen());
export function toggleStageLyrics() {
	fullscreen.lyrics = !fullscreen.lyrics;
	if (fullscreen.lyrics) fullscreen.upNext = false;
}
export function toggleStageUpNext() {
	fullscreen.upNext = !fullscreen.upNext;
	if (fullscreen.upNext) fullscreen.lyrics = false;
}

// ---------- wake lock ----------
type Sentinel = { release(): Promise<void>; released?: boolean; addEventListener?: (t: string, f: () => void) => void };
let lock: Sentinel | null = null;
let asking = false;
async function syncWakeLock() {
	const want = fullscreen.on && playback.playing && document.visibilityState === 'visible';
	if (!want) {
		const l = lock;
		lock = null;
		await l?.release().catch(() => {});
		return;
	}
	if ((lock && !lock.released) || asking) return;
	const wl = (navigator as { wakeLock?: { request(t: 'screen'): Promise<Sentinel> } }).wakeLock;
	if (!wl) return;
	asking = true;
	try {
		lock = await wl.request('screen');
		lock.addEventListener?.('release', () => (lock = null));
		if (!fullscreen.on || !playback.playing) void syncWakeLock();
	} catch {
		lock = null;
	} finally {
		asking = false;
	}
}

let started = false;
/** Wire the browser events (the layout calls this once). */
export function initFullscreen() {
	if (started || typeof document === 'undefined') return;
	started = true;
	// Leaving the browser's full screen by itself (Esc, F11, a swipe) leaves the stage too.
	document.addEventListener('fullscreenchange', () => {
		if (document.fullscreenElement) return;
		const ours = ownsBrowserFullscreen;
		ownsBrowserFullscreen = false;
		if (ours && fullscreen.on && !exiting) exitFullscreen();
	});
	// Back (or any history move) to an entry without the stage.
	addEventListener('popstate', () => {
		setTimeout(() => {
			if (fullscreen.on && !page.state.stage && !exiting) {
				exiting = true;
				fullscreen.on = false;
				fullscreen.lyrics = fullscreen.upNext = false;
				delete document.documentElement.dataset.stage;
				if (ownsBrowserFullscreen && document.fullscreenElement) document.exitFullscreen().catch(() => {});
				ownsBrowserFullscreen = false;
				void syncWakeLock();
				restoreFocus();
				setTimeout(() => (exiting = false), 300);
			}
		});
	});
	document.addEventListener('visibilitychange', () => void syncWakeLock());
	$effect.root(() => {
		$effect(() => {
			void playback.playing;
			void fullscreen.on;
			void syncWakeLock();
		});
	});
}
