// App updates. Desktop: the Tauri updater (signed bundles listed in the release's latest.json).
// Android: compares the latest GitHub release with this build and links the APK. iOS: nothing.
import { invoke } from '@tauri-apps/api/core';
import { getVersion } from '@tauri-apps/api/app';
import { load, save } from './store';

export const APK_URL = 'https://github.com/aka-nahal/mesic/releases/latest/download/mesic-android.apk';
export const CHECK_INTERVAL_MS = 24 * 60 * 60 * 1000;

type Kind = 'desktop' | 'android' | 'none';

export interface Available {
	version: string;
	notes: string;
	kind: 'desktop' | 'android';
}

interface Prefs {
	/** Check automatically at launch (at most once per CHECK_INTERVAL_MS). */
	auto: boolean;
	lastCheck: number;
}

export const updatePrefs = $state<Prefs>(load('mesic.updates', { auto: true, lastCheck: 0 }));
export const persistUpdatePrefs = () => save('mesic.updates', $state.snapshot(updatePrefs));

export const updates = $state({
	current: '',
	available: null as Available | null,
	checking: false,
	/** Download progress 0..1 while installing (null when idle). */
	progress: null as number | null,
	error: '',
	/** The banner was dismissed for this launch. */
	dismissed: false
});

/** Whether the launch check should run now. */
export function shouldAutoCheck(prefs: Prefs, now: number): boolean {
	return prefs.auto && now - prefs.lastCheck >= CHECK_INTERVAL_MS;
}

/** "v1.2.3" -> [1, 2, 3]; pre-releases and anything else -> null. */
export function parseVersion(v: string): [number, number, number] | null {
	const m = /^v?(\d+)\.(\d+)\.(\d+)$/.exec(v.trim());
	return m ? [Number(m[1]), Number(m[2]), Number(m[3])] : null;
}

export function isNewer(candidate: string, current: string): boolean {
	const a = parseVersion(candidate);
	const b = parseVersion(current);
	if (!a || !b) return false;
	for (let i = 0; i < 3; i++) if (a[i] !== b[i]) return a[i] > b[i];
	return false;
}

export function kindFor(os: string): Kind {
	if (os === 'android') return 'android';
	if (os === 'ios' || os === 'web') return 'none'; // web: the server serves the current player
	return 'desktop';
}

// The pending desktop update (has download/install methods); not reactive.
let pending: { downloadAndInstall: (cb?: (e: DownloadEvent) => void) => Promise<void> } | null = null;
type DownloadEvent = { event: 'Started'; data: { contentLength?: number } } | { event: 'Progress'; data: { chunkLength: number } } | { event: 'Finished' };

/** Checks for an update now. Returns what is available (also stored in `updates`). */
export async function checkForUpdates(os: string, now = Date.now()): Promise<Available | null> {
	const kind = kindFor(os);
	if (kind === 'none') return null;
	updates.checking = true;
	updates.error = '';
	try {
		updates.current ||= await getVersion();
		let found: Available | null = null;
		if (kind === 'android') {
			const r = await invoke<{ tag_name: string; body?: string | null } | null>('latest_release');
			if (r && isNewer(r.tag_name, updates.current)) found = { version: r.tag_name.replace(/^v/, ''), notes: r.body ?? '', kind };
		} else {
			const { check } = await import('@tauri-apps/plugin-updater');
			const u = await check();
			pending = u;
			if (u) found = { version: u.version, notes: u.body ?? '', kind };
		}
		updatePrefs.lastCheck = now;
		persistUpdatePrefs();
		updates.available = found;
		return found;
	} catch (e) {
		updates.error = String(e instanceof Error ? e.message : e);
		return null;
	} finally {
		updates.checking = false;
	}
}

/** Launch check: desktop and Android, when enabled and not done in the last 24 h. */
export async function initUpdates(os: string, now = Date.now()) {
	updates.current ||= await getVersion().catch(() => '');
	if (kindFor(os) !== 'none' && shouldAutoCheck(updatePrefs, now)) await checkForUpdates(os, now);
}

/** Desktop: download (with progress), install, relaunch. */
export async function installUpdate() {
	if (!pending) return;
	updates.error = '';
	updates.progress = 0;
	let total = 0;
	let got = 0;
	try {
		await pending.downloadAndInstall((e) => {
			if (e.event === 'Started') total = e.data.contentLength ?? 0;
			else if (e.event === 'Progress') {
				got += e.data.chunkLength;
				updates.progress = total ? Math.min(1, got / total) : 0;
			} else updates.progress = 1;
		});
		const { relaunch } = await import('@tauri-apps/plugin-process');
		await relaunch();
	} catch (e) {
		updates.error = String(e instanceof Error ? e.message : e);
		updates.progress = null;
	}
}

/** Android: open the release APK in the browser (Android installs it over this one). */
export async function openApk() {
	const { openUrl } = await import('@tauri-apps/plugin-opener');
	await openUrl(APK_URL);
}
