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
