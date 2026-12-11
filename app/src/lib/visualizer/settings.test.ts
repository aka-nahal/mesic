import { describe, expect, it } from 'vitest';
import { STYLE_CHOICES, chooseStyle, cycleStyle, defaultVisualizer, parseVisualizer, visualizer } from './settings.svelte';

describe('visualizer settings', () => {
	it('defaults to Halo, on, whole screen', () => {
		expect(parseVisualizer(null)).toEqual({ on: true, style: 'halo', calm: false, osFullscreen: true });
		expect(parseVisualizer('nonsense')).toEqual(defaultVisualizer());
	});

	it('keeps known values and drops the rest', () => {
		expect(parseVisualizer({ on: false, style: 'embers', calm: true, osFullscreen: false })).toEqual({ on: false, style: 'embers', calm: true, osFullscreen: false });
		expect(parseVisualizer({ on: 'yes', calm: 1 })).toEqual(defaultVisualizer());
	});

	it('falls back to Halo for a style the web lacks (Aurora)', () => {
		expect(parseVisualizer({ style: 'aurora' }).style).toBe('halo');
	});

	it('Off is the last choice and V cycles through it', () => {
		expect(STYLE_CHOICES.at(-1)).toBeNull();
		chooseStyle('embers');
		cycleStyle(1);
		expect(visualizer.on).toBe(false);
		cycleStyle(1);
		expect(visualizer).toMatchObject({ on: true, style: 'halo' });
		cycleStyle(-1);
		expect(visualizer.on).toBe(false);
		cycleStyle(-1);
		expect(visualizer).toMatchObject({ on: true, style: 'embers' });
	});
});
