// Group play: session state from the server, member actions, and (Listen together, or the Jam
// host) keeping the local engine in sync with the session's timeline.
//
// Sync: the server sends the timeline as (position_ms at server_time_ms) and schedules starts
// ~500 ms ahead. The local engine starts at serverToLocal(T) − latency, then every 2 s the drift
// loop compares the engine position with the expected one (core::sync::correction): rate nudges
// for small drift, seeks for big drift, seeks only (wider threshold) on coarse engines.
import { invoke } from '@tauri-apps/api/core';
import { playback, type Remote } from './playback.svelte';
import { connect } from './connect.svelte';
import { ws, on, onStatus, send, serverNow, serverToLocal, listenWs } from './ws.svelte';
import { CORRECTION_INTERVAL_MS, expectedPosition } from './sync';
import { driftStep, initialDrift } from './drift';
import { endedText, skipMode } from './groupqueue';
import { settings } from './settings.svelte';
import { rest } from './rest';
import { api } from './api';
import { toast, toastError } from './toast.svelte';
import { getSessionTrack, getTrack, stubTrack } from './tracks';
import { load, save } from './store';
import type { ClientMsg, GroupMode, GroupPermissions, GroupRecap, GroupState, Id, PermissionPreset, QueueItem, StreamUrl, Tier, Track } from './types';

export const REACTIONS = ['🔥', '❤️', '😂', '🙌', '💃', '🤯'];
/** Start preloading the next item this long before the current one ends. */
const PRELOAD_MS = 15_000;

export interface ChatLine { id: number; member_id: string; name: string; text: string; at: number; mine: boolean }
interface Floating { id: number; emoji: string; name: string; x: number }
interface Joined { code: string; share_url?: string; member_id: string; state: GroupState }

let seq = 0;

class Group {
	code = $state<string | null>(null);
	st = $state.raw<GroupState | null>(null);
	memberId = $state<string | null>(null);
	guest = $state(false);
	shareUrl = $state('');
	chat = $state<ChatLine[]>([]);
	unread = $state(0);
	chatOpen = false;
	floating = $state<Floating[]>([]);
	vote = $state.raw<{ action: string; votes: number; needed: number } | null>(null);
	recap = $state.raw<GroupRecap | null>(null);
	/** End reason once the session is over for this device (the recap screen shows). */
	ended = $state<string | null>(null);
	tracks = $state<Record<Id, Track>>({});
	/** Ticks for positions shown without local audio. */
	now = $state(Date.now());
	/** Last measured drift (ms), for the session screen. */
	drift = $state<number | null>(null);
	/** The sleep timer silenced this device; the session goes on (Play rejoins). */
	localPaused = $state(false);

	me = $derived(this.st?.members.find((m) => m.id === this.memberId));
	isHost = $derived(!!this.me?.is_host);
	/** This device plays audio: everyone in Listen together (guests too), only the host in a Jam. */
	audible = $derived(!!this.st && !this.localPaused && (this.st.mode === 'listen_together' || this.isHost));
	active = $derived(!!this.code && !this.ended);
	nowTrack = $derived(this.st?.now_playing ? this.trackOf(this.st.now_playing) : undefined);

	private started = false;
	private loadedItem: string | null = null;
	private anchor = '';
	private dstate = initialDrift();
	private chain: Promise<void> = Promise.resolve();
	private timers: ReturnType<typeof setInterval>[] = [];
	private serverUrl = '';

	trackOf(i: QueueItem): Track {
		return this.tracks[i.track_id] ?? stubTrack(i.track_id, i.duration_ms);
	}

	/** Group position now (without local latency), for display. */
	positionNow(at = this.now): number {
		const s = this.st;
		if (!s) return 0;
		const p = expectedPosition(s.state, s.position_ms, s.server_time_ms, at + ws.offsetMs);
		return s.now_playing?.duration_ms ? Math.min(p, s.now_playing.duration_ms) : p;
	}

	async init() {
		if (this.started) return;
		this.started = true;
		await listenWs();
		on('welcome', () => this.code && !this.ended && this.act({ type: 'group_join', code: this.code }, true));
		on('group_joined', (m) => (this.memberId = m.member_id));
		on('group', (m) => this.onState(m.state));
		on('group_scheduled', () => this.reconcile());
		on('group_reaction', (m) => {
			const id = ++seq;
			const name = this.st?.members.find((x) => x.id === m.member_id)?.name ?? '';
			this.floating.push({ id, emoji: m.emoji, name, x: 10 + Math.random() * 80 });
			setTimeout(() => (this.floating = this.floating.filter((f) => f.id !== id)), 2600);
		});
		on('group_chat', (m) => {
			this.chat.push({ id: ++seq, member_id: m.member_id, name: m.name, text: m.text, at: m.at, mine: m.member_id === this.memberId });
			if (this.chat.length > 200) this.chat.splice(0, this.chat.length - 200);
			if (!this.chatOpen && m.member_id !== this.memberId) this.unread++;
		});
		on('group_vote', (m) => {
			this.vote = m;
			setTimeout(() => this.vote === m && (this.vote = null), 10_000);
		});
		on('group_recap', (m) => (this.recap = m.recap));
		on('group_ended', (m) => void this.onEnded(m.reason));
		onStatus((up) => {
			// Back online: Welcome triggers the rejoin; the fresh state re-anchors playback.
			if (up) this.anchor = '';
		});
		const saved = load('mesic.group', { code: '' });
		if (saved.code) this.join(saved.code, true).catch(() => save('mesic.group', { code: '' }));
	}

	// ---------- joining ----------
	async create(mode: GroupMode, trackIds: Id[], preset: PermissionPreset) {
		const r = await rest<Joined>('POST', 'group', { mode, track_ids: trackIds.slice(0, 200), preset });
		await this.enter(r, false);
	}

	async join(code: string, quiet = false) {
		try {
			const r = await rest<Joined>('POST', `group/${encodeURIComponent(code.trim().toUpperCase())}/join`);
			await this.enter(r, false);
		} catch (e) {
			if (!quiet) toastError(e);
			throw e;
		}
	}

	/** Without an account: the guest pass stays in Rust, which also opens the socket. */
	async joinGuest(server: string, code: string, name: string) {
		await listenWs();
		this.serverUrl = server.replace(/\/+$/, '');
		const r = await invoke<{ member_id: string; state: GroupState }>('guest_join', { server, code: code.trim().toUpperCase(), name });
		await this.enter({ code: r.state.code, member_id: r.member_id, state: r.state, share_url: `${this.serverUrl}/join/${r.state.code}` }, true);
	}

	private async enter(r: Joined, guest: boolean) {
		this.code = r.code;
		this.memberId = r.member_id;
		this.guest = guest;
		this.shareUrl = r.share_url ?? '';
		this.chat = [];
		this.unread = 0;
		this.recap = null;
		this.ended = null;
		this.vote = null;
		this.loadedItem = null;
		this.anchor = '';
		this.localPaused = false;
		if (!guest) save('mesic.group', { code: r.code });
		connect.suspended = true;
		await playback.setPlaying(false);
		playback.remote = groupRemote;
		this.timers.forEach(clearInterval);
		this.timers = [setInterval(() => (this.now = Date.now()), 500), setInterval(() => void this.correct(), CORRECTION_INTERVAL_MS)];
		this.onState(r.state);
		if (!guest) this.act({ type: 'group_join', code: r.code }, true);
	}

	private onState(st: GroupState) {
		this.st = st;
		const ids = [st.now_playing, ...st.queue].filter((i): i is QueueItem => !!i).map((i) => i.track_id);
		for (const id of ids)
			if (!this.tracks[id]) void this.track(id).then((t) => t && (this.tracks[id] = t));
		this.reconcile();
	}

	/** Metadata of a session track (the session endpoints accept the guest pass too). */
	private track(id: Id) {
		return getSessionTrack(this.code ?? '', id, this.guest);
	}

	/** Stream URL of a session track; members fall back to their own access on older servers. */
	streamUrl(id: Id, tier: Tier): Promise<StreamUrl> {
		const p = api.groupStreamUrl(this.code ?? '', id, tier, this.guest);
		return this.guest ? p : p.catch(() => api.streamUrl(id, tier));
	}

	/** Sleep timer: stop this device's audio only. */
	pauseLocal() {
		this.localPaused = true;
		this.reconcile();
	}
	/** Back in sync after pauseLocal. */
	resumeLocal() {
		this.localPaused = false;
		this.anchor = '';
		this.reconcile();
	}

	private async onEnded(reason: string) {
		if (!this.code || this.ended) return;
		this.ended = reason;
		toast(endedText(reason));
		const code = this.code;
		await this.teardown();
		if (!this.recap && !this.guest && reason !== 'left') {
			this.recap = await rest<GroupRecap>('GET', `group/${code}/recap`).catch(() => null);
		}
		if (this.recap && !this.guest)
			for (const id of this.recap.tracks_played)
				if (!this.tracks[id]) void getTrack(id).then((t) => t && (this.tracks[id] = t));
	}

	private async teardown() {
		this.timers.forEach(clearInterval);
		this.timers = [];
		this.loadedItem = null;
		this.anchor = '';
		save('mesic.group', { code: '' });
		connect.suspended = false;
		if (playback.remote === groupRemote) playback.remote = null;
		await playback.restoreLocal();
		if (this.guest) await invoke('guest_leave').catch(() => {});
	}

	async leave() {
		const code = this.code;
		if (!code) return;
		await rest('POST', `group/${code}/leave`, undefined, this.guest).catch(() => {});
		await this.onEnded('left');
	}

	/** Closes the recap / ended screen. */
	dismiss() {
		this.code = null;
		this.st = null;
		this.ended = null;
		this.recap = null;
		this.memberId = null;
	}

	async saveRecap(name: string): Promise<Id | null> {
		if (!this.recap) return null;
		try {
			const r = await rest<{ playlist_id: Id; track_count: number }>('POST', `group/${this.recap.code}/save-playlist`, { name });
			toast(`Saved ${r.track_count} songs as a playlist`);
			return r.playlist_id;
		} catch (e) {
			toastError(e);
			return null;
		}
	}

	// ---------- actions (the server checks every one) ----------
	act(msg: ClientMsg, quiet = false) {
		send(msg).catch((e) => !quiet && toastError(e));
	}
	add(t: Track) {
		this.tracks[t.id] = t;
		this.act({ type: 'group_add', track_id: t.id });
	}
	skip() {
		const mode = this.st && skipMode(this.me, this.st.permissions);
		if (mode === 'vote') this.act({ type: 'group_vote_skip' });
		else this.act({ type: 'group_next' });
	}
	togglePlay() {
		this.act({ type: this.st?.state === 'playing' ? 'group_pause' : 'group_play' });
	}
	setPermissions(permissions: GroupPermissions) {
		this.act({ type: 'group_set_permissions', permissions });
	}
	sendChat(text: string) {
		const t = text.trim();
		if (t) this.act({ type: 'group_chat', text: t.slice(0, 500) });
	}

	// ---------- sync ----------
	/** Applies the session timeline to the engine (serialized: loads take a while). */
	private reconcile() {
		this.chain = this.chain.then(() => this.apply()).catch(() => {});
	}

	private expected() {
		const s = this.st!;
		return expectedPosition(s.state, s.position_ms, s.server_time_ms, serverNow());
	}

	private async apply() {
		const st = this.st;
		const eng = playback.engine;
		if (!st || !eng || this.ended) return;
		if (!this.audible) {
			if (this.loadedItem) {
				this.loadedItem = null;
				this.anchor = '';
				await playback.setPlaying(false);
			}
			return;
		}
		const np = st.now_playing;
		if (!np) {
			this.loadedItem = null;
			this.anchor = '';
			await playback.setPlaying(false);
			return;
		}
		// Re-anchoring (position moved to "now") keeps position − time constant: not a change.
		const key = `${np.item_id}|${st.state}|${st.state === 'playing' ? st.position_ms - st.server_time_ms : st.position_ms}`;
		if (key === this.anchor) return;
		this.anchor = key;
		const track = this.tracks[np.track_id] ?? (await this.track(np.track_id)) ?? stubTrack(np.track_id, np.duration_ms);
		const L = settings.latencyMs;
		const fresh = np.item_id !== this.loadedItem;
		this.loadedItem = np.item_id;
		this.dstate = initialDrift();
		await eng.setRate(1);
		if (st.state !== 'playing') {
			if (fresh) await playback.loadExternal(track, st.position_ms, 'pause');
			else {
				await playback.setPlaying(false);
				await eng.seek(st.position_ms);
			}
			return;
		}
		// The engine starts L ms early so the sound comes out at the group's time.
		const startLocal = serverToLocal(st.server_time_ms) - L;
		if (startLocal > Date.now() + 30) {
			if (fresh) await playback.loadExternal(track, st.position_ms, { atLocalMs: startLocal });
			else {
				await playback.setPlaying(false);
				await eng.seek(st.position_ms);
				playback.startAt(startLocal);
			}
			this.dstate.settleUntil = startLocal + 1000;
		} else {
			// Late (joined mid-track, reconnected): jump to where the group is now.
			if (fresh) await playback.loadExternal(track, this.expected() + L, 'play');
			else {
				await eng.seek(this.expected() + L);
				await playback.setPlaying(true);
			}
			this.dstate.settleUntil = Date.now() + 1000;
		}
	}

	/** Drift correction tick (every 2 s). */
	private async correct() {
		const st = this.st;
		const eng = playback.engine;
		const np = st?.now_playing;
		if (!st || !eng || !np || !this.audible || st.state !== 'playing' || this.loadedItem !== np.item_id || !playback.playing) return;
		if (serverNow() < st.server_time_ms + 300) return;
		const expected = this.expected() + settings.latencyMs;
		if (np.duration_ms && expected > np.duration_ms - 1000) return;
		const local = await eng.position();
		// Per-engine: without a precise (engine-side) clock the position is polled and coarse
		// (mobile plugin), so only seeks with a wider threshold are used there.
		const coarsePosition = !eng.capabilities().preciseSchedule;
		const step = driftStep(this.dstate, local, expected, Date.now(), { coarsePosition });
		this.drift = Math.round(step.drift);
		if (step.setRate !== undefined) await eng.setRate(step.setRate);
		if (step.seek !== undefined) await eng.seek(Math.max(0, step.seek));
		const next = st.queue[0];
		if (next && np.duration_ms && np.duration_ms - expected < PRELOAD_MS) playback.prefetch(this.trackOf(next));
	}
}

export const group = new Group();

/** Player controls during a session: they become group actions. */
const groupRemote: Remote = {
	get track() {
		return group.nowTrack;
	},
	get playing() {
		return !group.localPaused && group.st?.state === 'playing';
	},
	get positionMs() {
		return group.audible ? playback.positionMs : group.positionNow();
	},
	get label() {
		return `Group session ${group.code ?? ''}`;
	},
	// After the sleep timer silenced this device, Play rejoins the session instead of pausing it.
	toggle: () => (group.localPaused ? group.resumeLocal() : group.togglePlay()),
	next: () => group.skip(),
	prev: () => group.act({ type: 'group_seek', position_ms: 0 }),
	seek: (ms) => group.act({ type: 'group_seek', position_ms: Math.max(0, Math.round(ms)) }),
	playTracks(tracks, start) {
		const t = tracks[start];
		if (!t) return;
		group.add(t);
		toast(`Added “${t.title}” to the group queue`);
	},
	enqueue(tracks) {
		for (const t of tracks.slice(0, 20)) group.add(t);
		toast(tracks.length === 1 ? `Added “${tracks[0].title}” to the group queue` : `Added ${Math.min(20, tracks.length)} songs to the group queue`);
	},
	ended() {
		const np = group.st?.now_playing;
		if (np) group.act({ type: 'group_track_ended', item_id: np.item_id }, true);
	},
	sleep: () => group.pauseLocal(),
	streamUrl: (id, tier) => group.streamUrl(id, tier)
};

export const initGroup = () => group.init();
