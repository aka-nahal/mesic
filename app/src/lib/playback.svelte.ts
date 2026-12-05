// Engine-independent playback controller: queue, preload, play reports, resume, sleep timer.
// While a group session or another Connect device drives playback, `remote` takes over the
// transport controls and what the UI shows (see group.svelte.ts and connect.svelte.ts).
import { listen } from '@tauri-apps/api/event';
import { api } from './api';
import { autoplayAfter } from './discovery';
import { downloads } from './downloads.svelte';
import { createPlayer, eqGains, nextLoadToken, type MediaKey, type Player, type PlayerCaps } from './player';
import { isTauri } from './platform';
import { preloadKey } from './player/gapless';
import * as Q from './queue';
import { settings, streamTier } from './settings.svelte';
import { load, save } from './store';
import type { Id, StreamUrl, Tier, Track } from './types';

const PRELOAD_MS = 10_000;
const SKIP_MS = 30_000;
const toMs = (t: number) => (t > 1e12 ? t : t * 1000); // accept unix seconds or ms

/** Something else in charge of playback (a group session, another Connect device). */
export interface Remote {
	readonly track: Track | undefined;
	readonly playing: boolean;
	readonly positionMs: number;
	/** e.g. "Playing on Kitchen" or "Group session ABC123". */
	readonly label: string;
	toggle(): void;
	next(): void;
	prev(): void;
	seek(ms: number): void;
	/** A track list was tapped. */
	playTracks(tracks: Track[], start: number): void;
	/** "Play next" / "Add to queue" (a group session adds to its shared queue). */
	enqueue?(tracks: Track[]): void;
	/** The local engine finished the externally loaded track. */
	ended?(): void;
	/** Sleep timer ran out: silence this device's own output, never the shared session.
	 *  Without it the sleep timer has nothing to stop here (another device plays). */
	sleep?(): void;
	/** Stream URL for a track it loads (a group session hands these out to guests too). */
	streamUrl?(id: Id, tier: Tier): Promise<StreamUrl>;
}

class Playback {
	q = $state(Q.newQueue());
	shuffle = $state(false);
	playing = $state(false);
	positionMs = $state(0);
	rate = $state(1);
	error = $state('');
	/** Pause at this Date.now(), or at the end of the current track. */
	sleep = $state<number | 'track' | null>(null);
	/** Set while a group session or another device drives playback. */
	remote = $state.raw<Remote | null>(null);
	current = $derived(this.remote ? this.remote.track : Q.current(this.q));
	/** Bumped on every user-visible transport change (Connect reports them to the server). */
	changes = $state(0);
	/** What the UI shows (remote-aware). */
	get isPlaying() {
		return this.remote ? this.remote.playing : this.playing;
	}
	get pos() {
		return this.remote ? this.remote.positionMs : this.positionMs;
	}
	/** The sleep timer can act on this device (false while another Connect device plays). */
	get sleepAvailable() {
		return !this.remote || !!this.remote.sleep;
	}

	private player: Player | null = null;
	/** Track loaded by loadExternal (outside the queue). */
	private ext: Track | null = null;
	private autoplayBusy = false;
	private preloaded = new Map<Id, { url: string; exp: number }>();
	/** What the engine has preloaded (see preloadKey); '-' forces a refresh after a load. */
	private preloadedNext = '-';
	/** Engine features (EQ/crossfade are desktop-only). */
	caps = $state<PlayerCaps>({ eq: false, crossfade: false, gapless: false, rate: true, preciseSchedule: false });
	private listened = 0;
	private lastPos = 0;
	private startedAt = 0;
	private sleepTimer: ReturnType<typeof setTimeout> | undefined;
	private lastSave = 0;
	/** Token of the newest load request (see nextLoadToken); older loads must not act. */
	private loadSeq = 0;
	/** The queue ran out (or its playing track was removed): playback is stopped on `current`. */
	private stopped = false;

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
		this.caps = p.capabilities();
		await this.applyAudio();
		// OS media controls: Rust sends them as events in the app, the browser engine reports
		// its Media Session actions itself.
		if (isTauri) void listen<string>('media-key', (e) => this.mediaKey({ key: e.payload } as MediaKey));
		p.onMediaKey?.((k) => this.mediaKey(k));
		p.onPausedExternally?.(() => {
			if (!this.playing) return;
			this.playing = false;
			this.changes++;
		});
		// Resume where we left off (paused).
		const r = load('mesic.resume', { tracks: [] as Track[], index: -1, pos: 0, repeat: 'off' as Q.Repeat });
		if (r.tracks.length && r.index >= 0) {
			Q.setTracks(this.q, r.tracks, Math.min(r.index, r.tracks.length - 1));
			this.q.repeat = r.repeat;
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

	/** The engine (group sync drives it directly). */
	get engine(): Player | null {
		return this.player;
	}

	// ---------- queue actions ----------
	playTracks(tracks: Track[], start = 0, shuffle = false) {
		if (this.remote) return this.remote.playTracks(tracks, shuffle ? Math.floor(Math.random() * tracks.length) : start);
		this.report(false);
		this.changes++;
		Q.setTracks(this.q, tracks, start, shuffle);
		this.shuffle = shuffle;
		return this.loadCurrent(0, true);
	}
	playNext(tracks: Track[]) {
		if (this.remote?.enqueue) return this.remote.enqueue(tracks);
		const empty = this.q.index < 0;
		Q.playNext(this.q, tracks);
		return this.afterAdd(empty);
	}
	enqueue(tracks: Track[]) {
		if (this.remote?.enqueue) return this.remote.enqueue(tracks);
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
		this.changes++;
		this.q.index = i;
		return this.loadCurrent(0, true);
	}
	remove(i: number) {
		// While a group session or another device drives playback, the engine isn't the queue's.
		if (i !== this.q.index || this.remote) return Q.remove(this.q, i);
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
		if (this.remote) return this.remote.toggle();
		if (!this.player || !this.current) return;
		if (this.stopped) {
			// Finished: Play starts the current track again.
			await this.loadCurrent(0, true);
			this.changes++;
			return;
		}
		if (this.playing) await this.player.pause();
		else await this.player.play();
		this.playing = !this.playing;
		this.changes++;
	}
	next() {
		if (this.remote) return this.remote.next();
		this.report(false);
		if (Q.advance(this.q, false)) void this.loadCurrent(0, true);
		else void this.autoplay();
	}
	prev() {
		if (this.remote) return this.remote.prev();
		if (this.positionMs > 3000 || (this.q.index === 0 && this.q.repeat !== 'all')) return this.seek(0);
		this.report(false);
		Q.back(this.q);
		void this.loadCurrent(0, true);
	}
	async seek(ms: number) {
		if (this.remote) return this.remote.seek(ms);
		this.positionMs = this.lastPos = ms;
		this.changes++;
		await this.player?.seek(ms);
	}
	async setRate(r: number) {
		this.rate = r;
		await this.player?.setRate(r);
	}
	async setVolume(v: number) {
		settings.volume = v;
		this.changes++;
		await this.player?.setVolume(v);
	}

	// ---------- external control (group sync, Connect) ----------
	/** Loads `t` outside the queue (group play): plays now, stays paused, or starts at a local time. */
	async loadExternal(t: Track, startMs: number, start: 'play' | 'pause' | { atLocalMs: number }) {
		if (!this.player) return;
		this.report(false);
		const seq = (this.loadSeq = nextLoadToken());
		this.stopped = false;
		this.ext = t;
		this.error = '';
		this.positionMs = this.lastPos = startMs;
		this.listened = 0;
		this.startedAt = Date.now();
		try {
			const url = await this.url(t);
			if (seq !== this.loadSeq) return; // superseded while loading
			await this.player.load(url, startMs, { title: t.title, artist: t.artist, album: t.album, gainDb: t.gain_db, coverId: t.cover_id }, seq);
			if (seq !== this.loadSeq || this.ext !== t) return;
			if (start === 'play') {
				await this.player.play();
				this.playing = true;
			} else if (start === 'pause') {
				this.playing = false;
			} else {
				this.player.scheduleStart(start.atLocalMs);
				this.playing = true;
			}
		} catch (e) {
			if (seq !== this.loadSeq) return;
			this.error = String(e);
			this.playing = false;
		}
	}
	/** Engine play/pause without touching the queue (group sync, remote commands). */
	async setPlaying(on: boolean) {
		if (!this.player || on === this.playing) return;
		if (on) await this.player.play();
		else await this.player.pause();
		this.playing = on;
	}
	/** Starts the loaded track when the local clock reads `atLocalMs` (group play). */
	startAt(atLocalMs: number) {
		if (!this.player) return;
		this.player.scheduleStart(atLocalMs);
		this.playing = true;
	}
	/** Back to the local queue after a group session: reloads its current track, paused. */
	async restoreLocal() {
		this.report(false); // the group track's listen time
		this.ext = null;
		await this.player?.setRate(this.rate).catch(() => {});
		if (this.player && this.playing) await this.player.pause().catch(() => {});
		this.playing = false;
		const r = load('mesic.resume', { pos: 0 });
		if (Q.current(this.q)) await this.loadCurrent(r.pos, false).catch(() => {});
	}
	/** Replaces the local queue (Connect transfer/resume) and starts at `startMs`. */
	async playQueue(tracks: Track[], index: number, startMs: number, autoplay: boolean) {
		this.report(false);
		Q.setTracks(this.q, tracks, Math.max(0, Math.min(index, tracks.length - 1)));
		this.shuffle = false;
		await this.loadCurrent(startMs, autoplay);
	}
	/** Fetch a stream URL ahead of time (group play preloads the next queue item). */
	prefetch(t: Track) {
		if (this.preloaded.has(t.id) || downloads.isDone(t.id)) return;
		this.preloaded.set(t.id, { url: '', exp: 0 });
		this.streamUrl(t.id)
			.then((s) => this.preloaded.set(t.id, { url: s.url, exp: toMs(s.expires_at) }))
			.catch(() => this.preloaded.delete(t.id));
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
	/** Sleep timer ran out: silence this device only (a group session or other device goes on). */
	private async sleepNow() {
		if (this.remote) return this.remote.sleep?.();
		if (this.playing && !this.stopped) await this.toggle();
	}

	// ---------- internals ----------
	/** Pushes crossfade and EQ settings to the engine. */
	async applyAudio() {
		const p = this.player;
		if (!p) return;
		await p.setCrossfade(settings.crossfadeS).catch(() => {});
		await p.setEq(eqGains(settings.eqPreset, settings.eqCustom)).catch(() => {});
	}

	/** Hands the next queue track to the engine ahead of time (gapless / crossfade). */
	private preloadNext(t: Track | undefined, ms: number) {
		const next = Q.upcoming(this.q);
		const key = t ? preloadKey({ index: this.q.index, durationMs: t.duration_ms, positionMs: ms, next, crossfadeS: settings.crossfadeS, stopAfterTrack: this.sleep === 'track' }) : '';
		const p = this.player;
		if (key === this.preloadedNext || !p) return;
		this.preloadedNext = key;
		if (!key || !next) return void p.preload(null).catch(() => {});
		void (async () => {
			const url = await this.url(next, true);
			if (this.preloadedNext === key) await p.preload(url, next.gain_db);
		})().catch(() => {});
	}

	/** `keep`: remember a fetched stream URL so the later load() uses the very same URL. */
	private async url(t: Track, keep = false) {
		// Downloaded and unlocked: the in-app localhost server decrypts it (both engines take a URL).
		const local = await api.dlLocalUrl(t.id).catch(() => null);
		if (local) return local;
		if (downloads.isDone(t.id) && downloads.lockMessage && downloads.offline) throw new Error(downloads.lockMessage);
		const hit = this.preloaded.get(t.id);
		if (!keep) this.preloaded.delete(t.id);
		if (hit && hit.exp - Date.now() > 30_000) return hit.url;
		const s = await this.streamUrl(t.id);
		if (keep) this.preloaded.set(t.id, { url: s.url, exp: toMs(s.expires_at) });
		return s.url;
	}

	private streamUrl(id: Id) {
		return this.remote?.streamUrl ? this.remote.streamUrl(id, streamTier()) : api.streamUrl(id, streamTier());
	}

	private async loadCurrent(startMs: number, autoplay: boolean) {
		const t = Q.current(this.q);
		if (!t || !this.player) return;
		// Loads can finish out of order (a network stream vs a local download): only the newest acts.
		const seq = (this.loadSeq = nextLoadToken());
		this.stopped = false;
		this.ext = null;
		this.preloadedNext = '-';
		this.error = '';
		this.positionMs = this.lastPos = startMs;
		this.listened = 0;
		this.startedAt = Date.now();
		this.persist();
		try {
			const url = await this.url(t);
			if (seq !== this.loadSeq) return;
			await this.player.load(url, startMs, { title: t.title, artist: t.artist, album: t.album, gainDb: t.gain_db, coverId: t.cover_id }, seq);
			if (seq !== this.loadSeq) return;
			if (this.rate !== 1) await this.player.setRate(this.rate);
			if (autoplay) await this.player.play();
			else if (this.playing) await this.player.pause();
			this.playing = autoplay;
		} catch (e) {
			if (seq !== this.loadSeq) return;
			this.error = String(e);
			this.playing = false;
		}
	}

	/** Stops on the current track, keeping the queue (Play restarts it, new tracks load next). */
	private async stop() {
		this.loadSeq = nextLoadToken(); // a load still in flight must not start playing
		this.stopped = true;
		this.listened = 0;
		const was = this.playing;
		this.playing = false;
		this.changes++;
		if (was) await this.player?.pause().catch(() => {});
	}

	private tick(ms: number) {
		const d = ms - this.lastPos;
		if (d > 0 && d < 2000) this.listened += d;
		this.lastPos = this.positionMs = ms;
		const t = this.current;
		const next = Q.upcoming(this.q);
		if (this.remote || this.ext) return;
		if (t && next && next.id !== t.id && t.duration_ms - ms < PRELOAD_MS) this.prefetch(next);
		this.preloadNext(t, ms);
		if (Date.now() - this.lastSave > 5000) this.persist();
	}

	private ended() {
		this.report(true);
		if (this.ext) {
			this.playing = false;
			this.remote?.ended?.();
			if (this.sleep === 'track') {
				this.sleep = null;
				this.remote?.sleep?.();
			}
			return;
		}
		if (this.sleep === 'track') {
			void this.player?.pause(); // the engine may already have moved on to a preloaded track
			this.sleep = null;
			this.playing = false;
			this.changes++;
			return;
		}
		if (Q.advance(this.q, true)) void this.loadCurrent(0, true).then(() => this.changes++);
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
			this.changes++;
		} catch {
			await this.stop();
		} finally {
			this.autoplayBusy = false;
		}
	}

	/** Report the current play; listens under 30 s that didn't finish count as skips. */
	private report(finished: boolean) {
		const t = this.ext ?? Q.current(this.q);
		if (!t || this.listened < 1000) return;
		api.reportPlay({ track_id: t.id, listened_ms: Math.round(this.listened), skipped: !finished && this.listened < SKIP_MS, played_at: Math.floor(this.startedAt / 1000) }).catch(() => {});
		this.listened = 0;
	}

	private persist() {
		if (this.ext) return;
		this.lastSave = Date.now();
		save('mesic.resume', { tracks: this.q.items.map((i) => i.track), index: this.q.index, pos: Math.round(this.positionMs), repeat: this.q.repeat });
	}
}

export const playback = new Playback();
