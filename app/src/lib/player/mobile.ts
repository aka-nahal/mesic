// Mobile engine: tauri-plugin-native-audio (Media3 ExoPlayer + MediaSession on Android, AVPlayer + NowPlaying on iOS).
// The plugin plays one source at a time and has no volume, gain, EQ or playlist API: setVolume,
// ReplayGain, setEq and setCrossfade are no-ops, and capabilities() says so. Preload is best effort:
// it warms the server/HTTP side so the next setSource starts faster, but a short gap remains.
import * as na from 'tauri-plugin-native-audio-api';
import { nextLoadToken, scheduleAt, type Player, type PlayerCaps } from './types';

const caps: PlayerCaps = { eq: false, crossfade: false, gapless: false, rate: true, preciseSchedule: false };
const PREFETCH_BYTES = 256 * 1024;

export async function mobilePlayer(): Promise<Player> {
	await na.initialize();
	let ended = () => {}, time = (_ms: number) => {}, error = (_m: string) => {};
	let last = '';
	let prefetched = '';
	let latest = 0;
	await na.addStateListener((s) => {
		time(s.currentTime * 1000);
		if (s.status !== last) {
			if (s.status === 'ended') ended();
			if (s.status === 'error') error(s.error ?? 'playback error');
			last = s.status;
		}
	});
	const p: Player = {
		async load(url, startMs = 0, meta, token = nextLoadToken()) {
			if (token < latest) return; // a newer load was already requested
			latest = token;
			last = '';
			await na.setSource({ src: url, title: meta?.title, artist: meta?.artist });
			if (startMs > 0 && token === latest) await na.seekTo(startMs / 1000);
		},
		async preload(url) {
			if (!url || url === prefetched) return;
			prefetched = url;
			await fetch(url, { headers: { Range: `bytes=0-${PREFETCH_BYTES - 1}` } })
				.then((r) => r.arrayBuffer())
				.catch(() => {});
		},
		play: async () => void (await na.play()),
		pause: async () => void (await na.pause()),
		seek: async (ms) => void (await na.seekTo(ms / 1000)),
		setRate: async (r) => void (await na.setRate(r)),
		setVolume: async () => {},
		setCrossfade: async () => {},
		setEq: async () => {},
		position: async () => (await na.getState()).currentTime * 1000,
		capabilities: () => caps,
		onEnded: (cb) => void (ended = cb),
		onTimeUpdate: (cb) => void (time = cb),
		onError: (cb) => void (error = cb),
		scheduleStart: (at) => scheduleAt(at, () => void p.play())
	};
	return p;
}
