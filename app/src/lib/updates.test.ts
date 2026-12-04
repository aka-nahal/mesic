import { beforeEach, describe, expect, it, vi } from 'vitest';

const invoke = vi.fn();
const check = vi.fn();
vi.mock('@tauri-apps/api/core', () => ({ invoke: (...a: unknown[]) => invoke(...a) }));
vi.mock('@tauri-apps/api/app', () => ({ getVersion: async () => '0.2.0' }));
vi.mock('@tauri-apps/plugin-updater', () => ({ check: () => check() }));
vi.mock('@tauri-apps/plugin-process', () => ({ relaunch: vi.fn() }));
vi.mock('@tauri-apps/plugin-opener', () => ({ openUrl: vi.fn() }));
const u = await import('./updates.svelte');
const DAY = u.CHECK_INTERVAL_MS;

beforeEach(() => {
	invoke.mockReset();
	check.mockReset();
	u.updatePrefs.auto = true;
	u.updatePrefs.lastCheck = 0;
	u.updates.available = null;
});

describe('update checks', () => {
	it('runs the launch check at most once per 24 h', async () => {
		check.mockResolvedValue(null);
		const t0 = 10 * DAY;
		await u.initUpdates('linux', t0);
		expect(check).toHaveBeenCalledTimes(1);
		expect(u.updatePrefs.lastCheck).toBe(t0);
		await u.initUpdates('linux', t0 + DAY - 1);
		expect(check).toHaveBeenCalledTimes(1);
		await u.initUpdates('linux', t0 + DAY);
		expect(check).toHaveBeenCalledTimes(2);
	});

	it('does not check when the toggle is off, nor on iOS', async () => {
		u.updatePrefs.auto = false;
		await u.initUpdates('windows', 10 * DAY);
		expect(check).not.toHaveBeenCalled();
		u.updatePrefs.auto = true;
		await u.initUpdates('ios', 10 * DAY);
		expect(check).not.toHaveBeenCalled();
		expect(invoke).not.toHaveBeenCalled();
		expect(u.shouldAutoCheck({ auto: false, lastCheck: 0 }, 10 * DAY)).toBe(false);
	});

	it('desktop: exposes the updater result', async () => {
		check.mockResolvedValue({ version: '0.3.0', body: 'notes', downloadAndInstall: vi.fn() });
		const a = await u.checkForUpdates('macos', 10 * DAY);
		expect(a).toEqual({ version: '0.3.0', notes: 'notes', kind: 'desktop' });
		expect(u.updates.available?.version).toBe('0.3.0');
	});

	it('android: compares the latest release tag with the app version', async () => {
		invoke.mockResolvedValue({ tag_name: 'v0.3.0', body: 'new' });
		expect(await u.checkForUpdates('android', 10 * DAY)).toEqual({ version: '0.3.0', notes: 'new', kind: 'android' });
		expect(invoke).toHaveBeenCalledWith('latest_release');
		expect(check).not.toHaveBeenCalled();
		invoke.mockResolvedValue({ tag_name: 'v0.2.0' });
		expect(await u.checkForUpdates('android')).toBeNull();
		invoke.mockResolvedValue({ tag_name: 'v0.10.0-rc.1' });
		expect(await u.checkForUpdates('android')).toBeNull();
		invoke.mockResolvedValue(null); // no releases yet
		expect(await u.checkForUpdates('android')).toBeNull();
	});

	it('compares versions numerically', () => {
		expect(u.isNewer('v0.10.0', '0.9.9')).toBe(true);
		expect(u.isNewer('1.0.0', '1.0.0')).toBe(false);
		expect(u.isNewer('0.1.9', '0.2.0')).toBe(false);
		expect(u.isNewer('garbage', '0.1.0')).toBe(false);
	});
});
