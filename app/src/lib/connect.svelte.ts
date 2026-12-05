// Connect: device picker, remote control, transfer and resume. The server keeps one playback
// state per user; the device named in `state.device_id` plays, the others show it and send
// commands. This device reports its own changes (throttled) while it is the one playing.
import { untrack } from 'svelte';
import { ws, on, send, serverNow, connectWs } from './ws.svelte';
import { playback, type Remote } from './playback.svelte';
import { expectedPosition } from './sync';
import { getTrack, getTracks, remember } from './tracks';
import { settings } from './settings.svelte';
import { toastError } from './toast.svelte';
import { throttle } from './throttle';
import type { PlaybackState, RemoteCommand, Track } from './types';

/** Minimum gap between two UpdatePlayback messages. */
export const UPDATE_THROTTLE_MS = 500;
/** Queue ids sent with each update (the server accepts up to 10 000). */
const QUEUE_SENT = 500;

class Connect {
	/** Latest playback state from the server (any device). */
	state = $state.raw<PlaybackState | null>(null);
	remoteTrack = $state.raw<Track | undefined>(undefined);
	/** Offered at startup when another (offline) device was playing last. */
	resumeOffer = $state.raw<{ state: PlaybackState; track: Track; device: string } | null>(null);
	/** Ticks while a remote device plays, so its position moves. */
	now = $state(Date.now());
	/** A group session drives playback: Connect stays out of the way. */
	suspended = false;

	activeId = $derived(this.state?.device_id ?? null);
	activeDevice = $derived(ws.devices.find((d) => d.id === this.activeId));
	/** Another online device is the one playing. */
	isRemote = $derived(!!this.activeDevice && this.activeId !== ws.deviceId);

	private helloPending = false;
	private started = false;
	private ticker: ReturnType<typeof setInterval> | undefined;

	async init() {
		if (this.started) return;
		this.started = true;
		on('welcome', () => {
			this.helloPending = true;
			setTimeout(() => (this.helloPending = false), 3000);
		});
		on('playback', (m) => void this.onPlayback(m.state));
		on('command', (m) => void this.onCommand(m.command));
		const sendUpdate = throttle(() => this.sendUpdate(), UPDATE_THROTTLE_MS);
		$effect.root(() => {
			$effect(() => {
				const n = playback.changes;
				untrack(() => n && !this.suspended && !playback.remote && sendUpdate());
			});
			$effect(() => {
				void [ws.devices, ws.deviceId, this.state];
				untrack(() => this.syncRemoteMode());
			});
		});
		await connectWs();
	}

	/** Shows the active remote device in the player (or gives local control back). */
	private syncRemoteMode() {
		if (this.suspended) return;
		if (this.isRemote) {
			if (playback.remote !== remote) {
				void playback.setPlaying(false);
				playback.remote = remote;
				clearInterval(this.ticker);
				// Only drives the on-screen position: skipped while the window is hidden.
				this.ticker = setInterval(() => !document.hidden && (this.now = Date.now()), 500);
			}
		} else if (playback.remote === remote) {
			playback.remote = null;
			clearInterval(this.ticker);
		}
	}

	private snapshot(): PlaybackState | null {
		const t = playback.current;
		if (!t) return null;
		return {
			track_id: t.id,
			state: playback.playing ? 'playing' : 'paused',
			position_ms: Math.max(0, Math.round(playback.positionMs)),
			server_time_ms: Math.round(serverNow()),
			queue: playback.q.items.slice(0, QUEUE_SENT).map((i) => i.track.id),
			device_id: null,
			volume: Math.min(1, Math.max(0, settings.volume))
		};
	}

	private sendUpdate() {
		const st = this.snapshot();
		if (!st || !ws.connected || this.suspended || playback.remote) return;
		this.state = { ...st, device_id: ws.deviceId };
		send({ type: 'update_playback', state: st }).catch(() => {});
	}

	private async onPlayback(st: PlaybackState) {
		const hello = this.helloPending;
		this.helloPending = false;
		this.state = st;
		this.remoteTrack = st.track_id ? ((await getTrack(st.track_id)) ?? undefined) : undefined;
		if (this.suspended) return;
		const mine = st.device_id === ws.deviceId;
		if (mine && !hello) return this.takeOver(st);
		if (hello && !mine && st.track_id && this.remoteTrack && !ws.devices.some((d) => d.id === st.device_id)) {
			this.resumeOffer = { state: st, track: this.remoteTrack, device: 'your other device' };
		}
	}

	/** Playback was moved to this device: load the queue at the current position. */
	private async takeOver(st: PlaybackState) {
		if (playback.remote === remote) playback.remote = null;
		clearInterval(this.ticker);
		this.resumeOffer = null;
		if (!st.track_id) return;
		const local = playback.q.items.map((i) => i.track);
		remember(local);
		let ids = st.queue.length ? st.queue : [st.track_id];
		let idx = Math.max(0, ids.indexOf(st.track_id));
		const from = Math.max(0, idx - 20);
		ids = ids.slice(from, from + 120);
		idx -= from;
		const tracks = await getTracks(ids);
		const at = Math.max(0, tracks.findIndex((t) => t.id === st.track_id));
		if (!tracks.length) return;
		const pos = expectedPosition(st.state, st.position_ms, st.server_time_ms, serverNow());
		await playback.playQueue(tracks, at, Math.min(pos, tracks[at].duration_ms || pos), st.state === 'playing');
		if (st.volume >= 0 && st.volume <= 1 && Math.abs(st.volume - settings.volume) > 0.001) await playback.setVolume(st.volume);
		playback.changes++;
	}

	private async onCommand(c: RemoteCommand) {
		if (this.suspended) return;
		if (playback.remote === remote) playback.remote = null;
		switch (c.type) {
			case 'play':
				if (c.track_id && c.track_id !== playback.current?.id) {
					const i = playback.q.items.findIndex((x) => x.track.id === c.track_id);
					if (i >= 0) await playback.jump(i);
					else {
						const t = await getTrack(c.track_id);
						if (t) await playback.playTracks([t]);
					}
					if (c.position_ms) await playback.seek(c.position_ms);
				} else {
					if (c.position_ms !== null && c.position_ms !== undefined) await playback.seek(c.position_ms);
					if (!playback.playing) await playback.toggle();
				}
				break;
			case 'pause':
				if (playback.playing) await playback.toggle();
				break;
			case 'next':
				playback.next();
				break;
			case 'previous':
				playback.prev();
				break;
			case 'seek':
				await playback.seek(c.position_ms);
				break;
			case 'volume':
				await playback.setVolume(c.volume);
				break;
		}
	}

	command(command: RemoteCommand, target = this.activeId) {
		if (!target) return;
		send({ type: 'command', target_device: target, command }).catch(toastError);
	}

	/** Moves playback to `deviceId`, keeping the position. */
	async transferTo(deviceId: string) {
		try {
			if (deviceId !== ws.deviceId && !playback.remote && playback.current) {
				// Make sure the server has this device's exact position first.
				const st = this.snapshot();
				if (st) await send({ type: 'update_playback', state: st });
			}
			await send({ type: 'transfer', target_device: deviceId });
		} catch (e) {
			toastError(e);
		}
	}

	/** Starts `tracks` on another device (tapping a track while it is active). */
	async playOn(deviceId: string, tracks: Track[], start: number) {
		const t = tracks[start];
		if (!t) return;
		remember(tracks);
		const st: PlaybackState = {
			track_id: t.id, state: 'playing', position_ms: 0, server_time_ms: Math.round(serverNow()),
			queue: tracks.slice(0, QUEUE_SENT).map((x) => x.id), device_id: null, volume: this.state?.volume ?? settings.volume
		};
		try {
			await send({ type: 'update_playback', state: st });
			await send({ type: 'transfer', target_device: deviceId });
		} catch (e) {
			toastError(e);
		}
	}

	setRemoteVolume(v: number) {
		if (this.state) this.state = { ...this.state, volume: v };
		this.command({ type: 'volume', volume: v });
	}

	async acceptResume() {
		const o = this.resumeOffer;
		this.resumeOffer = null;
		if (!o) return;
		await this.takeOver({ ...o.state, state: 'playing', position_ms: o.state.position_ms, server_time_ms: serverNow() });
	}
}

export const connect = new Connect();

/** Player controls while another device plays. */
const remote: Remote = {
	get track() {
		return connect.remoteTrack;
	},
	get playing() {
		return connect.state?.state === 'playing';
	},
	get positionMs() {
		const s = connect.state;
		if (!s) return 0;
		void connect.now; // re-read on every tick; the clock itself is read now (the ticker pauses while hidden)
		const p = expectedPosition(s.state, s.position_ms, s.server_time_ms, Date.now() + ws.offsetMs);
		const d = connect.remoteTrack?.duration_ms;
		return d ? Math.min(p, d) : p;
	},
	get label() {
		return `Playing on ${connect.activeDevice?.name ?? 'another device'}`;
	},
	toggle() {
		const playing = connect.state?.state === 'playing';
		if (connect.state) connect.state = { ...connect.state, state: playing ? 'paused' : 'playing', position_ms: remote.positionMs, server_time_ms: serverNow() };
		connect.command(playing ? { type: 'pause' } : { type: 'play', track_id: null, position_ms: null });
	},
	next: () => connect.command({ type: 'next' }),
	prev: () => connect.command({ type: 'previous' }),
	seek: (ms) => connect.command({ type: 'seek', position_ms: Math.max(0, Math.round(ms)) }),
	playTracks: (tracks, start) => connect.activeId && void connect.playOn(connect.activeId, tracks, start)
};

export const initConnect = () => connect.init();
