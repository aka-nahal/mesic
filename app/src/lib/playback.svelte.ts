// Playback controller around the browser engine: queue, preload, play reports, resume, sleep
// timer, and the streaming quality (tier per network, mid-song switches, Auto's step-down).
import { api } from './api';
import { autoplayAfter } from './discovery';
import { createPlayer, nextLoadToken, type MediaKey, type Player } from './player';
import { preloadKey } from './player/gapless';
import { codecMime, fromStream, type StreamQuality, type Tier } from './quality';
import { onSwitch, plan, quality, reportStall, watchNetwork } from './quality.svelte';
import * as Q from './queue';
import { persistSettings, settings } from './settings.svelte';
import { load, save } from './store';
import { errorText } from './toast.svelte';
import type { Id, PlayFrom, StreamUrl, Track } from './types';

/** A stream URL plus what it plays. */
interface Resolved {
	url: string;
	exp: number;
	quality: StreamQuality;
}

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
	/** Where the queue was started from ("PLAYING FROM ALBUM"); null when unknown. */
	from = $state<PlayFrom | null>(null);
	/** The stream is loading or ran dry while it should play. */
	buffering = $state(false);
	current = $derived(Q.current(this.q));

	private player: Player | null = null;
	private autoplayBusy = false;
	/** Stream URLs fetched ahead, by `id:tier` (a tier change makes them useless). */
	private preloaded = new Map<string, Resolved | null>();
	/** What the engine has preloaded (see preloadKey); '-' forces a refresh after a load. */
	private preloadedNext = '-';
	private listened = 0;
	private lastPos = 0;
	private startedAt = 0;
	private sleepTimer: ReturnType<typeof setTimeout> | undefined;
	private lastSave = 0;
	/** Token of the newest load request (see nextLoadToken); older loads must not act. */
	private loadSeq = 0;
	/** The queue ran out (or its playing track was removed): playback is stopped on `current`. */
	private stopped = false;
	/** A track load in flight: whether it will play (null when no load is pending). */
	private pending: { autoplay: boolean; startMs: number } | null = null;

	async init() {
		if (this.player) return;
		const p = (this.player = createPlayer());
		p.onTimeUpdate((ms) => this.tick(ms));
		p.onEnded(() => this.ended());
		p.onError((m, code) => {
			// An original this browser can't decode: play High instead.
			if (code === 4 && quality.current?.tier === 'original' && !quality.current.unplayable) {
				void this.switchTier({ unplayable: quality.current.codec });
				return;
			}
			this.error = m;
			this.playing = false;
			this.buffering = false;
			quality.switching = false;
		});
		p.onStall(() => {
			this.buffering = true;
			reportStall();
		});
		p.onPlaying(() => {
			this.buffering = false;
			quality.switching = false;
		});
		onSwitch(() => void this.switchTier());
		watchNetwork();
		await p.setVolume(settings.volume);
		// OS media controls (Media Session actions).
		p.onMediaKey((k) => this.mediaKey(k));
		p.onPausedExternally(() => (this.playing = false));
		// Resume where we left off (paused).
		const r = load('mesic.resume', { tracks: [] as Track[], index: -1, pos: 0, repeat: 'off' as Q.Repeat, from: null as PlayFrom | null });
		if (r.tracks.length && r.index >= 0) {
			Q.setTracks(this.q, r.tracks, Math.min(r.index, r.tracks.length - 1));
			this.q.repeat = r.repeat;
			this.from = r.from && typeof r.from === 'object' && typeof r.from.title === 'string' ? r.from : null;
			await this.loadCurrent(r.pos, false).catch(() => {});
		}
	}

	private mediaKey(k: MediaKey) {
		if (k.key === 'toggle') void this.toggle();
		else if (k.key === 'play' && !this.playing) void this.toggle();
		else if (k.key === 'pause' && this.playing) void this.toggle();
		else if (k.key === 'next') this.next();
		else if (k.key === 'previous') this.prev();
		else if (k.key === 'seek') void this.seek(k.ms);
	}

	// ---------- queue actions ----------
	/** Replace the queue with `tracks` and play from `start`; `from` names where they came from. */
	playTracks(tracks: Track[], start = 0, shuffle = false, from: PlayFrom | null = null) {
		this.report(false);
		Q.setTracks(this.q, tracks, start, shuffle);
		this.shuffle = shuffle;
		this.from = from;
		return this.loadCurrent(0, true);
	}
	playNext(tracks: Track[]) {
		const empty = this.q.index < 0;
		Q.playNext(this.q, tracks);
		return this.afterAdd(empty);
	}
	enqueue(tracks: Track[]) {
		const empty = this.q.index < 0;
		Q.enqueue(this.q, tracks);
		return this.afterAdd(empty);
	}
	/** An empty queue starts the added tracks; a finished one moves on to them, ready for Play. */
	private afterAdd(empty: boolean) {
		if (empty) return this.loadCurrent(0, true);
		if (this.stopped && this.q.index + 1 < this.q.items.length) {
			this.q.index++;
			return this.loadCurrent(0, false);
		}
	}
	jump(i: number) {
		this.report(false);
		this.q.index = i;
		return this.loadCurrent(0, true);
	}
	remove(i: number) {
		if (i !== this.q.index) return Q.remove(this.q, i);
		// The current track goes: count what was heard of it, then move on (or stop).
		this.report(false);
		const wasLast = i === this.q.items.length - 1;
		const playing = this.playing && !this.stopped;
		Q.remove(this.q, i);
		if (this.q.index < 0) return this.stop();
		if (wasLast) {
			if (this.q.repeat !== 'all') return this.stop(); // never restart the previous track
			this.q.index = 0;
		}
		return this.loadCurrent(0, playing);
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
		if (this.stopped) {
			// Finished: Play starts the current track again.
			await this.loadCurrent(0, true);
			return;
		}
		if (this.playing) {
			await this.player.pause();
			this.buffering = false;
		} else await this.player.play();
		this.playing = !this.playing;
	}
	next() {
		this.report(false);
		if (Q.advance(this.q, false)) void this.loadCurrent(0, true);
		else void this.autoplay();
	}
	prev() {
		if (this.positionMs > 3000 || (this.q.index === 0 && this.q.repeat !== 'all')) return this.seek(0);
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
		settings.volume = Math.min(1, Math.max(0, v));
		await this.player?.setVolume(settings.volume);
		clearTimeout(this.volumeSave);
		this.volumeSave = setTimeout(() => persistSettings(), 400);
	}
	private volumeSave: ReturnType<typeof setTimeout> | undefined;

	/** Volume 0–1 (saved in settings). */
	get volume() {
		return settings.volume;
	}

	/** Position of the audio element right now in ms (the visualizer's clock). */
	clockMs(): number {
		return this.player?.now() ?? this.positionMs;
	}
	/** Playback rate right now (0 while paused). */
	rateNow(): number {
		return this.player?.rateNow() ?? 0;
	}

	/**
	 * Mid-song quality switch: the current track again at the planned tier, from where it is,
	 * keeping the play state. `unplayable` names a codec this browser can't play (High instead).
	 */
	async switchTier(o: { unplayable?: string } = {}) {
		const t = this.current;
		const p = this.player;
		if (!t || !p || this.stopped) return;
		const seq = (this.loadSeq = nextLoadToken());
		this.preloaded.clear();
		this.preloadedNext = '-';
		// A track still loading (this switch replaces that load): its start and its play intent.
		const loading = this.pending;
		this.pending = null;
		const resume = loading ? loading.autoplay : this.playing;
		const at = () => (loading ? loading.startMs : p.now() || this.positionMs);
		quality.switching = true;
		try {
			const r = await this.resolve(t, o.unplayable);
			if (seq !== this.loadSeq) return;
			// The server streams a tier it hasn't built yet without Range support, so the new stream
			// could only start from 0:00. Have it built first (a ranged request waits for the file);
			// the old stream keeps playing meanwhile.
			if (at() > 1000) await p.preload(r.url).catch(() => {});
			if (seq !== this.loadSeq) return;
			this.error = '';
			await p.load(r.url, at(), this.meta(t), seq);
			if (seq !== this.loadSeq) return;
			quality.current = r.quality;
			if (this.rate !== 1) await p.setRate(this.rate);
			if (resume) await p.play();
			else {
				if (this.playing) await p.pause();
				quality.switching = false;
				this.buffering = false;
			}
			this.playing = resume;
		} catch (e) {
			if (seq !== this.loadSeq) return;
			quality.switching = false;
			this.error = errorText(e);
			this.playing = false;
			this.buffering = false;
		}
	}

	/** Fetch the next track's stream URL ahead of time, so the switch needs no request. */
	private prefetch(t: Track) {
		const key = `${t.id}:${plan().tier}`;
		if (this.preloaded.has(key)) return;
		this.preloaded.set(key, null);
		this.resolve(t)
			.then((r) => this.preloaded.set(key, r))
			.catch(() => this.preloaded.delete(key));
	}
	setSleep(minutes: number | 'track' | null) {
		clearTimeout(this.sleepTimer);
		this.sleep = typeof minutes === 'number' ? Date.now() + minutes * 60_000 : minutes;
		if (typeof minutes === 'number')
			this.sleepTimer = setTimeout(() => {
				this.sleep = null;
				void this.sleepNow();
			}, minutes * 60_000);
	}
	/** Sleep timer ran out. */
	private async sleepNow() {
		if (this.playing && !this.stopped) await this.toggle();
	}

	// ---------- internals ----------
	/** Hands the next queue track to the engine ahead of time (it warms the stream). */
	private preloadNext(t: Track | undefined, ms: number) {
		const next = Q.upcoming(this.q);
		const key = t ? preloadKey({ index: this.q.index, durationMs: t.duration_ms, positionMs: ms, next, stopAfterTrack: this.sleep === 'track' }) : '';
		const p = this.player;
		if (key === this.preloadedNext || !p) return;
		this.preloadedNext = key;
		if (!key || !next) return void p.preload(null).catch(() => {});
		void (async () => {
			const r = await this.url(next, true);
			if (this.preloadedNext === key) await p.preload(r.url, next.gain_db);
		})().catch(() => {});
	}

	/** `keep`: remember a fetched stream URL so the later load() uses the very same URL. */
	private async url(t: Track, keep = false): Promise<Resolved> {
		const key = `${t.id}:${plan().tier}`;
		const hit = this.preloaded.get(key);
		if (!keep) this.preloaded.delete(key);
		if (hit && hit.exp - Date.now() > 30_000) return hit;
		const r = await this.resolve(t);
		if (keep) this.preloaded.set(key, r);
		return r;
	}

	/**
	 * Stream URL for `t` at the planned tier. An original in a format this browser can't play
	 * (or `unplayable`, after a decode error) is asked for again at High.
	 */
	private async resolve(t: Track, unplayable?: string): Promise<Resolved> {
		const pl = plan();
		let tier: Tier = unplayable && pl.tier === 'original' ? 'high' : pl.tier;
		let s: StreamUrl = await api.streamUrl(t.id, tier);
		let bad = unplayable;
		if (!bad && tier === 'original' && s.codec && this.player && !this.player.canPlay(codecMime(s.codec))) {
			bad = s.codec;
			tier = 'high';
			s = await api.streamUrl(t.id, tier);
		}
		const flags = bad ? { ...pl.flags, unplayable: bad } : pl.flags;
		return { url: s.url, exp: toMs(s.expires_at), quality: fromStream(s, tier, pl.choice, pl.network, flags) };
	}

	private meta(t: Track) {
		return { title: t.title, artist: t.artist, album: t.album, gainDb: t.gain_db, coverId: t.cover_id };
	}

	private async loadCurrent(startMs: number, autoplay: boolean) {
		const t = Q.current(this.q);
		if (!t || !this.player) return;
		// Loads can finish out of order (slow stream URL requests): only the newest acts.
		const seq = (this.loadSeq = nextLoadToken());
		this.stopped = false;
		this.preloadedNext = '-';
		this.error = '';
		this.positionMs = this.lastPos = startMs;
		this.listened = 0;
		this.startedAt = Date.now();
		this.buffering = autoplay;
		quality.switching = false;
		this.persist();
		const pending = (this.pending = { autoplay, startMs });
		const done = () => {
			if (this.pending === pending) this.pending = null;
		};
		try {
			const r = await this.url(t);
			if (seq !== this.loadSeq) return done();
			await this.player.load(r.url, startMs, this.meta(t), seq);
			if (seq !== this.loadSeq) return done();
			done();
			quality.current = r.quality;
			if (this.rate !== 1) await this.player.setRate(this.rate);
			if (autoplay) await this.player.play();
			else if (this.playing) await this.player.pause();
			this.playing = autoplay;
		} catch (e) {
			done();
			if (seq !== this.loadSeq) return;
			this.error = errorText(e);
			this.playing = false;
			this.buffering = false;
		}
	}

	/** Stops on the current track, keeping the queue (Play restarts it, new tracks load next). */
	private async stop() {
		this.loadSeq = nextLoadToken(); // a load still in flight must not start playing
		this.stopped = true;
		this.listened = 0;
		const was = this.playing;
		this.playing = false;
		this.buffering = false;
		if (was) await this.player?.pause().catch(() => {});
	}

	private tick(ms: number) {
		if (this.buffering && this.playing && ms !== this.lastPos) this.buffering = false;
		const d = ms - this.lastPos;
		if (d > 0 && d < 2000) this.listened += d;
		this.lastPos = this.positionMs = ms;
		const t = this.current;
		const next = Q.upcoming(this.q);
		if (t && next && next.id !== t.id && t.duration_ms - ms < PRELOAD_MS) this.prefetch(next);
		this.preloadNext(t, ms);
		if (Date.now() - this.lastSave > 5000) this.persist();
	}

	private ended() {
		this.report(true);
		if (this.sleep === 'track') {
			void this.player?.pause(); // the engine may already have moved on to a preloaded track
			this.sleep = null;
			this.playing = false;
			return;
		}
		if (Q.advance(this.q, true)) void this.loadCurrent(0, true);
		else void this.autoplay();
	}

	/** Queue ran out (by itself or by Next): append similar tracks (settings.autoplay) and keep going, else stop. */
	private async autoplay() {
		if (this.autoplayBusy) return;
		if (!settings.autoplay || !this.q.items.length) return this.stop();
		this.autoplayBusy = true;
		try {
			const recent = this.q.items.slice(-10).map((i) => i.track.id);
			const known = new Set(this.q.items.map((i) => i.track.id));
			const more = (await autoplayAfter(recent)).filter((t) => !known.has(t.id));
			if (!more.length) throw new Error('nothing to add');
			Q.enqueue(this.q, more);
			Q.advance(this.q, false);
			await this.loadCurrent(0, true);
		} catch {
			await this.stop();
		} finally {
			this.autoplayBusy = false;
		}
	}

	/** Report the current play; listens under 30 s that didn't finish count as skips. */
	private report(finished: boolean) {
		const t = Q.current(this.q);
		if (!t || this.listened < 1000) return;
		api.reportPlay({ track_id: t.id, listened_ms: Math.round(this.listened), skipped: !finished && this.listened < SKIP_MS, played_at: Math.floor(this.startedAt / 1000) }).catch(() => {});
		this.listened = 0;
	}

	private persist() {
		this.lastSave = Date.now();
		save('mesic.resume', { tracks: this.q.items.map((i) => i.track), index: this.q.index, pos: Math.round(this.positionMs), repeat: this.q.repeat, from: this.from });
	}
}

export const playback = new Playback();
