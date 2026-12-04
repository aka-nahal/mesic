// Desktop engine: symphonia + cpal/rodio DSP in src-tauri (see src-tauri/src/audio.rs).
import { invoke } from '@tauri-apps/api/core';
import { listen } from '@tauri-apps/api/event';
import { nextLoadToken, type Player, type PlayerCaps } from './types';

const caps: PlayerCaps = { eq: true, crossfade: true, gapless: true, rate: true, preciseSchedule: true };

export function desktopPlayer(): Player {
	return {
		load: (url, startMs = 0, meta, token = nextLoadToken()) =>
			invoke('player_load', { url, startMs, gainDb: meta?.gainDb ?? null, title: meta?.title ?? '', artist: meta?.artist ?? '', album: meta?.album ?? '', token }),
		preload: (url, gainDb) => invoke('player_preload', { url, gainDb: gainDb ?? null }),
		play: () => invoke('player_play'),
		pause: () => invoke('player_pause'),
		seek: (ms) => invoke('player_seek', { ms: Math.max(0, Math.round(ms)) }),
		setRate: (rate) => invoke('player_set_rate', { rate }),
		setVolume: (volume) => invoke('player_set_volume', { volume }),
		setCrossfade: (seconds) => invoke('player_set_crossfade', { seconds }),
		setEq: (gains) => invoke('player_set_eq', { gains }),
		position: () => invoke<number>('player_position'),
		capabilities: () => caps,
		// Fired at natural ends and when the engine switches to the preloaded track by itself.
		onEnded: (cb) => void listen('player://ended', () => cb()),
		onTimeUpdate: (cb) => void listen<number>('player://time', (e) => cb(e.payload)),
		onError: (cb) => void listen<string>('player://error', (e) => cb(e.payload)),
		// Sample-accurate: the audio callback starts at the frame that plays at `at`.
		scheduleStart: (at) => void invoke('player_schedule_start', { atMs: at })
	};
}
