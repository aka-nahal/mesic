// Download queue/state mirror of src-tauri/src/downloads.rs, plus online/offline tracking.
import { listen } from '@tauri-apps/api/event';
import { api } from './api';
import { LOCK_MESSAGES } from './dl';
import type { DlItem, DlSettings, DlStatus, Id, Track } from './types';

type Conn = EventTarget & { type?: string };
const connection = () => (navigator as { connection?: Conn }).connection;

class Downloads {
	items = $state<DlItem[]>([]);
	status = $state<DlStatus | null>(null);
	/** Live progress between list refreshes. */
	progress = $state<Record<Id, { bytes: number; total: number | null }>>({});
	browserOnline = $state(typeof navigator === 'undefined' ? true : navigator.onLine);

	byId = $derived(new Map(this.items.map((i) => [i.track.id, i])));
	offline = $derived(!this.browserOnline || this.status?.online === false);
	lockMessage = $derived(this.status?.locked ? LOCK_MESSAGES[this.status.locked] : null);

	private started = false;

	async init() {
		if (this.started) return;
		this.started = true;
		await listen('downloads://changed', () => void this.refresh());
		await listen<{ id: Id; bytes: number; total: number | null }>('downloads://progress', (e) => {
			this.progress[e.payload.id] = { bytes: e.payload.bytes, total: e.payload.total };
		});
		addEventListener('online', () => {
			this.browserOnline = true;
			api.dlCheckin().then((s) => (this.status = s)).catch(() => {});
		});
		addEventListener('offline', () => (this.browserOnline = false));
		// "Download on Wi-Fi only": Network Information API where the webview has it (Android);
		// elsewhere (desktop, iOS) the connection counts as Wi-Fi.
		const c = connection();
		const report = () => void api.dlSetNetwork(connection()?.type === 'cellular').catch(() => {});
		report();
		c?.addEventListener('change', report);
		await this.refresh();
	}

	async refresh() {
		const [items, status] = await Promise.all([api.dlList(), api.dlStatus()]);
		this.items = items;
		this.status = status;
	}

	isDone = (id: Id) => this.byId.get(id)?.state === 'done';
	add = (tracks: Track[]) => api.dlAdd($state.snapshot(tracks) as Track[]);
	remove = (ids: Id[]) => api.dlRemove(ids);
	retry = (ids: Id[]) => api.dlRetry(ids);
	async setSettings(patch: Partial<DlSettings>) {
		if (!this.status) return;
		const s = { ...this.status.settings, ...patch };
		this.status.settings = s;
		await api.dlSetSettings(s);
	}
	async checkin() {
		this.status = await api.dlCheckin();
	}
}

export const downloads = new Downloads();
