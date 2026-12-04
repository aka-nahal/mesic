// Desktop engine: rodio + symphonia in src-tauri (see src-tauri/src/audio.rs).
import { invoke } from '@tauri-apps/api/core';
import { listen } from '@tauri-apps/api/event';
import { scheduleAt, type Player } from './types';

export function desktopPlayer(): Player {
	const p: Player = {
		load: (url, startMs = 0, meta) =>
			invoke('player_load', { url, startMs, gainDb: meta?.gainDb ?? null, title: meta?.title ?? '', artist: meta?.artist ?? '', album: meta?.album ?? '' }),
		play: () => invoke('player_play'),
		pause: () => invoke('player_pause'),
		seek: (ms) => invoke('player_seek', { ms }),
		setRate: (rate) => invoke('player_set_rate', { rate }),
		setVolume: (volume) => invoke('player_set_volume', { volume }),
		position: () => invoke<number>('player_position'),
		onEnded: (cb) => void listen('player://ended', () => cb()),
		onTimeUpdate: (cb) => void listen<number>('player://time', (e) => cb(e.payload)),
		onError: (cb) => void listen<string>('player://error', (e) => cb(e.payload)),
		scheduleStart: (at) => scheduleAt(at, () => void p.play())
	};
	return p;
}
