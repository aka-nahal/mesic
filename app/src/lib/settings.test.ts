import { describe, expect, it, vi } from 'vitest';

vi.mock('./web/http', () => ({ webCall: async () => ({ autoplay_default: false }), webBytes: async () => new ArrayBuffer(0) }));
const { applyServerDefaults, loadServerDefaults, settings } = await import('./settings.svelte');

describe('autoplay default from the server', () => {
	it('applies until the user sets the toggle', async () => {
		settings.autoplay = true;
		settings.autoplaySet = false;
		await loadServerDefaults();
		expect(settings.autoplay).toBe(false);
		applyServerDefaults({ autoplay_default: true });
		expect(settings.autoplay).toBe(true);
		settings.autoplay = false;
		settings.autoplaySet = true; // the user's choice wins
		applyServerDefaults({ autoplay_default: true });
		expect(settings.autoplay).toBe(false);
		applyServerDefaults(null);
		expect(settings.autoplay).toBe(false);
	});
});

const { migrateSettings } = await import('./settings.svelte');

describe('settings migration', () => {
	it('turns the old per-network tiers into choices; old defaults become Auto', () => {
		expect(migrateSettings({ wifiTier: 'high', mobileTier: 'normal' }).quality).toEqual({ wifi: 'auto', mobile: 'auto', dataSaver: false });
		expect(migrateSettings({ wifiTier: 'original', mobileTier: 'low' }).quality).toEqual({ wifi: 'original', mobile: 'low', dataSaver: false });
		const m = migrateSettings({ wifiTier: 'low', volume: 0.4, autoplay: false, onboarded: true });
		expect(m).toMatchObject({ volume: 0.4, autoplay: false, onboarded: true, theme: 'dark', trueBlack: false });
		expect('wifiTier' in m).toBe(false);
	});
	it('keeps current settings and drops junk', () => {
		const q = { wifi: 'normal', mobile: 'nonsense', dataSaver: true };
		expect(migrateSettings({ quality: q, theme: 'light', trueBlack: true }).quality).toEqual({ wifi: 'normal', mobile: 'auto', dataSaver: true });
		expect(migrateSettings({ theme: 'sepia', volume: 'loud' })).toMatchObject({ theme: 'dark', volume: 1 });
		expect(migrateSettings({}).quality.wifi).toBe('auto');
	});
});
