import { Hct } from '@material/material-color-utilities';
import { describe, expect, it } from 'vitest';
import { BRAND, accent, backdrop, backdropDeep, fromColors, glow, hex, opaquePixels, paletteOfPixels, paletteVars, visualColors } from './palette';

const toneOf = (h: string) => Hct.fromInt(parseInt(h.slice(1, 7), 16) | 0xff000000).tone;
const chromaOf = (h: string) => Hct.fromInt(parseInt(h.slice(1, 7), 16) | 0xff000000).chroma;
const hueOf = (h: string) => Hct.fromInt(parseInt(h.slice(1, 7), 16) | 0xff000000).hue;

/** RGBA bytes of `n` pixels of each colour. */
function image(colors: [number, number, number, number][], n = 200): Uint8ClampedArray {
	const out = new Uint8ClampedArray(colors.length * n * 4);
	let i = 0;
	for (const [r, g, b, a] of colors) for (let k = 0; k < n; k++) out.set([r, g, b, a], (i++) * 4);
	return out;
}

describe('artwork palette', () => {
	it('falls back to the brand palette without colours', () => {
		expect(fromColors(new Map())).toBe(BRAND);
		expect(BRAND.fallback).toBe(true);
		expect(hex(0xffd42a6c)).toBe('#d42a6c');
	});

	it('takes the seed from the art and keeps tones readable', () => {
		const p = paletteOfPixels(image([[30, 90, 200, 255], [240, 200, 40, 255]]));
		expect(p.fallback).toBe(false);
		// Dark backdrop at tone 26 (chroma ≤ 48), light at tone 88 (≤ 36).
		expect(toneOf(backdrop(p, 'dark'))).toBeCloseTo(26, 0);
		expect(chromaOf(backdrop(p, 'dark'))).toBeLessThanOrEqual(48.5);
		expect(toneOf(backdrop(p, 'light'))).toBeCloseTo(88, 0);
		expect(toneOf(backdropDeep(p, 'dark'))).toBeCloseTo(12, 0);
		expect(toneOf(glow(p, 'dark'))).toBeCloseTo(46, 0);
		expect(toneOf(accent(p, 'dark'))).toBeCloseTo(78, 0);
		expect(toneOf(accent(p, 'light'))).toBeCloseTo(38, 0);
		// The two hues are apart.
		expect(Math.abs(p.seed.hue - p.secondary.hue)).toBeGreaterThanOrEqual(12);
	});

	it('keeps nearly greyscale art nearly grey', () => {
		// Grey dominant, faintly warm second colour (chroma ~10).
		const p = fromColors(new Map([[0xff404040, 900], [0xff7a6a5a, 300]]));
		expect(p.seed.chroma).toBeCloseTo(6, 0);
		expect(chromaOf(backdrop(p, 'dark'))).toBeLessThan(8);
		// Pure grey has nothing to score: the brand pink seeds it (as in the app).
		expect(paletteOfPixels(image([[40, 40, 40, 255]])).seed.chroma).toBeGreaterThan(40);
	});

	it('rotates a second hue that is too close to the seed', () => {
		const p = fromColors(new Map([[0xffd42a6c, 500], [0xffc8306a, 400]]));
		expect(Math.abs(((p.secondary.hue - p.seed.hue + 360) % 360) - 40)).toBeLessThan(2);
	});

	it('skips translucent pixels and caps the visualizer chroma', () => {
		expect(opaquePixels(new Uint8ClampedArray([255, 0, 0, 255, 0, 255, 0, 100]))).toEqual([0xffff0000]);
		const v = visualColors(BRAND);
		for (const c of [v.primary, v.secondary]) expect(chromaOf(c)).toBeLessThanOrEqual(70.5);
		expect(v.glow).toMatch(/^#[0-9a-f]{6}99$/);
		expect(hueOf(v.primary)).toBeCloseTo(BRAND.seed.hue, -1);
		expect(paletteVars(BRAND, 'dark')).toMatch(/^--pal-backdrop: #[0-9a-f]{6}; --pal-deep: #[0-9a-f]{6}; --pal-glow: .*--pal-on-accent: #[0-9a-f]{6}$/);
	});
});
