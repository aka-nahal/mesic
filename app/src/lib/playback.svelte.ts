// Engine-independent playback controller: queue, preload, play reports, resume, sleep timer.
import { listen } from '@tauri-apps/api/event';
import { api } from './api';
import { downloads } from './downloads.svelte';
import { createPlayer, type Player } from './player';
import * as Q from './queue';
import { settings, streamTier } from './settings.svelte';
import { load, save } from './store';
import type { Id, Track } from './types';

const PRELOAD_MS = 10_000;
const SKIP_MS = 30_000;
const toMs = (t: number) => (t > 1e12 ? t : t * 1000); // accept unix seconds or ms

class Playback {
	q = $state(Q.newQueue());
	shuffle = $state(false);
	playing = $state(false);
	positionMs = $state(0);
	rate = $state(1);
	error = $state('');
	/** Pause at this Date.now(), or at the end of the current track. */
	sleep = $state<number | 'track' | null>(null);
	current = $derived(Q.current(this.q));

	private player: Player | null = null;
	private preloaded = new Map<Id, { url: string; exp: number }>();
	private listened = 0;
	private lastPos = 0;
	private startedAt = 0;
	private sleepTimer: ReturnType<typeof setTimeout> | undefined;
	private lastSave = 0;

	async init() {
		if (this.player) return;
		const p = (this.player = await createPlayer());
		p.onTimeUpdate((ms) => this.tick(ms));
		p.onEnded(() => this.ended());
		p.onError((m) => {
			this.error = m;
			this.playing = false;
		});
		await p.setVolume(settings.volume);
		void listen<string>('media-key', (e) => {
			const k = e.payload;
			if (k === 'toggle') this.toggle();
			else if (k === 'play' && !this.playing) this.toggle();
			else if (k === 'pause' && this.playing) this.toggle();
			else if (k === 'next') this.next();
			else if (k === 'previous') this.prev();
		});
		// Resume where we left off (paused).
		const r = load('mesic.resume', { tracks: [] as Track[], index: -1, pos: 0, repeat: 'off' as Q.Repeat });
		if (r.tracks.length && r.index >= 0) {
			Q.setTracks(this.q, r.tracks, Math.min(r.index, r.tracks.length - 1));
			this.q.repeat = r.repeat;
			await this.loadCurrent(r.pos, false).catch(() => {});
		}
	}

	// ---------- queue actions ----------
	playTracks(tracks: Track[], start = 0, shuffle = false) {
		this.report(false);
		Q.setTracks(this.q, tracks, start, shuffle);
		this.shuffle = shuffle;
		return this.loadCurrent(0, true);
	}
	playNext(tracks: Track[]) {
		const empty = this.q.index < 0;
		Q.playNext(this.q, tracks);
		if (empty) void this.loadCurrent(0, true);
	}
	enqueue(tracks: Track[]) {
		const empty = this.q.index < 0;
		Q.enqueue(this.q, tracks);
		if (empty) void this.loadCurrent(0, true);
	}
	jump(i: number) {
		this.report(false);
		this.q.index = i;
		return this.loadCurrent(0, true);
	}
	remove(i: number) {
		const wasCurrent = i === this.q.index;
		Q.remove(this.q, i);
		if (wasCurrent && this.q.index >= 0) void this.loadCurrent(0, this.playing);
	}
	move = (from: number, to: number) => Q.move(this.q, from, to);
	toggleShuffle() {
		this.shuffle = !this.shuffle;
		Q.setShuffle(this.q, this.shuffle);
	}
	cycleRepeat() {
		this.q.repeat = this.q.repeat === 'off' ? 'all' : this.q.repeat === 'all' ? 'one' : 'off';
	}

	// ---------- transport ----------
	async toggle() {
		if (!this.player || !this.current) return;
		if (this.playing) await this.player.pause();
		else await this.player.play();
		this.playing = !this.playing;
	}
	next() {
		this.report(false);
		if (Q.advance(this.q, false)) void this.loadCurrent(0, true);
	}
	prev() {
		if (this.positionMs > 3000 || this.q.index === 0) return this.seek(0);
		this.report(false);
		Q.back(this.q);
		void this.loadCurrent(0, true);
	}
	async seek(ms: number) {
		this.positionMs = this.lastPos = ms;
		await this.player?.seek(ms);
	}
	async setRate(r: number) {
		this.rate = r;
		await this.player?.setRate(r);
	}
	async setVolume(v: number) {
		settings.volume = v;
		await this.player?.setVolume(v);
	}
	setSleep(minutes: number | 'track' | null) {
		clearTimeout(this.sleepTimer);
		this.sleep = typeof minutes === 'number' ? Date.now() + minutes * 60_000 : minutes;
		if (typeof minutes === 'number')
			this.sleepTimer = setTimeout(() => {
				this.sleep = null;
				if (this.playing) void this.toggle();
			}, minutes * 60_000);
	}

	// ---------- internals ----------
	private async url(t: Track) {
		// Downloaded and unlocked: the in-app localhost server decrypts it (both engines take a URL).
		const local = await api.dlLocalUrl(t.id).catch(() => null);
		if (local) return local;
		if (downloads.isDone(t.id) && downloads.lockMessage && downloads.offline) throw new Error(downloads.lockMessage);
		const hit = this.preloaded.get(t.id);
		this.preloaded.delete(t.id);
		if (hit && hit.exp - Date.now() > 30_000) return hit.url;
		return (await api.streamUrl(t.id, streamTier())).url;
	}

	private async loadCurrent(startMs: number, autoplay: boolean) {
		const t = this.current;
		if (!t || !this.player) return;
		this.error = '';
		this.positionMs = this.lastPos = startMs;
		this.listened = 0;
		this.startedAt = Date.now();
		this.persist();
		try {
			await this.player.load(await this.url(t), startMs, { title: t.title, artist: t.artist, album: t.album, gainDb: t.gain_db });
			if (this.rate !== 1) await this.player.setRate(this.rate);
			if (autoplay) await this.player.play();
			this.playing = autoplay;
		} catch (e) {
			this.error = String(e);
			this.playing = false;
		}
	}

	private tick(ms: number) {
		const d = ms - this.lastPos;
		if (d > 0 && d < 2000) this.listened += d;
		this.lastPos = this.positionMs = ms;
		const t = this.current;
		const next = Q.upcoming(this.q);
		if (t && next && next.id !== t.id && t.duration_ms - ms < PRELOAD_MS && !this.preloaded.has(next.id) && !downloads.isDone(next.id)) {
			this.preloaded.set(next.id, { url: '', exp: 0 });
			api.streamUrl(next.id, streamTier())
				.then((s) => this.preloaded.set(next.id, { url: s.url, exp: toMs(s.expires_at) }))
				.catch(() => this.preloaded.delete(next.id));
		}
		if (Date.now() - this.lastSave > 5000) this.persist();
	}

	private ended() {
		this.report(true);
		if (this.sleep === 'track') {
			this.sleep = null;
			this.playing = false;
			return;
		}
		if (Q.advance(this.q, true)) void this.loadCurrent(0, true);
		else this.playing = false;
	}

	/** Report the current play; listens under 30 s that didn't finish count as skips. */
	private report(finished: boolean) {
		const t = this.current;
		if (!t || this.listened < 1000) return;
		api.reportPlay({ track_id: t.id, listened_ms: Math.round(this.listened), skipped: !finished && this.listened < SKIP_MS, played_at: Math.floor(this.startedAt / 1000) }).catch(() => {});
		this.listened = 0;
	}

	private persist() {
		this.lastSave = Date.now();
		save('mesic.resume', { tracks: this.q.items.map((i) => i.track), index: this.q.index, pos: Math.round(this.positionMs), repeat: this.q.repeat });
	}
}

export const playback = new Playback();
