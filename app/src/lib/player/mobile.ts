// Mobile engine: tauri-plugin-native-audio (Media3 ExoPlayer + MediaSession on Android, AVPlayer + NowPlaying on iOS).
// The plugin has no volume control (system volume applies) and no gain, so setVolume/ReplayGain are no-ops here.
import * as na from 'tauri-plugin-native-audio-api';
import { scheduleAt, type Player } from './types';

export async function mobilePlayer(): Promise<Player> {
	await na.initialize();
	let ended = () => {}, time = (_ms: number) => {}, error = (_m: string) => {};
	let last = '';
	await na.addStateListener((s) => {
		time(s.currentTime * 1000);
		if (s.status !== last) {
			if (s.status === 'ended') ended();
			if (s.status === 'error') error(s.error ?? 'playback error');
			last = s.status;
		}
	});
	const p: Player = {
		async load(url, startMs = 0, meta) {
			last = '';
			await na.setSource({ src: url, title: meta?.title, artist: meta?.artist });
			if (startMs > 0) await na.seekTo(startMs / 1000);
		},
		play: async () => void (await na.play()),
		pause: async () => void (await na.pause()),
		seek: async (ms) => void (await na.seekTo(ms / 1000)),
		setRate: async (r) => void (await na.setRate(r)),
		setVolume: async () => {},
		position: async () => (await na.getState()).currentTime * 1000,
		onEnded: (cb) => void (ended = cb),
		onTimeUpdate: (cb) => void (time = cb),
		onError: (cb) => void (error = cb),
		scheduleStart: (at) => scheduleAt(at, () => void p.play())
	};
	return p;
}
