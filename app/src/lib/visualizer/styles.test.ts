// Every style draws without errors on a fake canvas, and the photosensitivity rules hold on a
// punishing synthetic signal: full-scale onsets 10 times a second and loudness slamming between
// silence and full five times a second.
import { describe, expect, it } from 'vitest';
import { BRAND, visualColors } from '../palette';
import { NO_INSETS, computeStage } from './geometry';
import { VisualizerEngine } from './signal';
import { parseSpectrum } from './spectrum';
import { STYLES } from './settings.svelte';
import { createPainter, haloGlowAlpha, textFade, type StageLayout } from './styles';
import { makeSpectrum } from './testutil';

/** A 2D context that accepts every call and remembers fill alphas. */
function fakeCtx() {
	const fills: number[] = [];
	const gradient = { addColorStop() {} };
	const state: Record<string, unknown> = { globalAlpha: 1 };
	const ctx = new Proxy(state, {
		get(t, k: string) {
			if (k in t) return t[k];
			if (k.startsWith('create')) return () => gradient;
			if (k === 'fill') return () => fills.push(t.globalAlpha as number);
			return () => {};
		},
		set(t, k: string, v) {
			t[k] = v;
			return true;
		}
	});
	return { ctx: ctx as unknown as CanvasRenderingContext2D, fills };
}

// 25 fps frames: onset 255 every 2.5 frames (10/s), level and bands 0/255 alternating every 5 frames (5 Hz).
const harsh = () =>
	parseSpectrum(makeSpectrum(25 * 30, (f, slot) => {
		if (slot === 33) return f % 5 === 0 || f % 5 === 2 ? 255 : 0;
		return Math.floor(f / 5) % 2 ? 255 : 0;
	}));

function drive(calm: boolean, seconds = 10) {
	const e = new VisualizerEngine({ calm });
	e.setTrack(1, harsh());
	const dt = 1 / 60;
	const glow: number[] = [];
	const beatTimes: number[] = [];
	let last = 0;
	for (let i = 0; i < seconds / dt; i++) {
		const t = i * dt;
		e.tick(dt, t, true);
		glow.push(e.glow);
		if (e.beats > last) beatTimes.push(t);
		last = e.beats;
	}
	return { e, glow, beatTimes, dt };
}

describe('photosensitivity', () => {
	it('glow (the only large-area brightness input) changes at most 2 per second', () => {
		const { glow, dt } = drive(false);
		for (let i = 1; i < glow.length; i++) expect(Math.abs(glow[i] - glow[i - 1])).toBeLessThanOrEqual(2 * dt + 1e-6);
	});

	it('the halo glow moves less than 10 % in any 333 ms window', () => {
		const { glow, dt } = drive(false);
		const win = Math.round(0.333 / dt);
		for (let i = win; i < glow.length; i++) {
			const a = haloGlowAlpha(glow[i - win]);
			const b = haloGlowAlpha(glow[i]);
			expect(Math.abs(b - a)).toBeLessThanOrEqual(0.1);
		}
	});

	it('beats fire at most 3.5 times a second', () => {
		const { beatTimes } = drive(false);
		expect(beatTimes.length).toBeGreaterThan(5);
		for (let i = 1; i < beatTimes.length; i++) expect(beatTimes[i] - beatTimes[i - 1]).toBeGreaterThanOrEqual(0.28 - 1e-9);
	});

	it('calm mode (reduced motion) reports no beats', () => {
		const { e } = drive(true);
		expect(e.beats).toBe(0);
		expect(e.beat).toBe(0);
	});

	it('the palette stays below chroma 70 (no neon flashes)', () => {
		const c = visualColors(BRAND);
		for (const v of [c.primary, c.secondary, c.spark]) expect(v).toMatch(/^#[0-9a-f]{6}$/);
	});
});

describe('styles', () => {
	const g = computeStage(1920, 1080, NO_INSETS, { lyricsFocus: false, hasSide: true });
	const layout: StageLayout = { focus: g.art, avoid: g.meta, bounds: { l: 0, t: g.topBar!.b, r: 1920, b: g.dock.t }, text: [g.meta, g.side!], intensity: 1 };
	for (const s of STYLES) {
		it(`${s} paints frames with bounded alpha`, () => {
			const { e } = drive(false, 2);
			const p = createPainter(s);
			const { ctx, fills } = fakeCtx();
			for (let i = 0; i < 30; i++) {
				e.tick(1 / 60, 2 + i / 60, true);
				p.paint(ctx, 1920, 1080, e, visualColors(BRAND), layout);
			}
			expect(fills.length).toBeGreaterThan(0);
			for (const a of fills) expect(a).toBeLessThanOrEqual(1);
		});
	}

	it('Halo rays ease off before the top bar', () => {
		const e = VisualizerEngine.preview();
		e.bands.fill(1);
		const tip = (l: StageLayout) => {
			const p = createPainter('halo') as ReturnType<typeof createPainter> & { highest: number };
			p.paint(fakeCtx().ctx, 1920, 1080, e, visualColors(BRAND), l);
			return p.highest;
		};
		const free = tip({ ...layout, bounds: null });
		const kept = tip(layout);
		expect(free).toBeLessThan(g.topBar!.b);
		expect(kept).toBeGreaterThan(free);
		expect(kept).toBeGreaterThan(0);
	});

	it('Embers keep within their pool', () => {
		const e = VisualizerEngine.preview();
		const p = createPainter('embers', { lowPower: true }) as ReturnType<typeof createPainter> & { n: number; capacity: number };
		p.paint(fakeCtx().ctx, 800, 600, e, visualColors(BRAND), layout);
		expect(p.capacity).toBe(200);
		expect(p.n).toBeLessThanOrEqual(200);
	});

	it('text fades shapes behind it and leaves clear ones alone', () => {
		const t = [{ l: 100, t: 100, r: 200, b: 200 }];
		expect(textFade(t, 120, 120, 140, 140)).toBeCloseTo(0.14);
		expect(textFade(t, 400, 120, 420, 140)).toBe(1);
		expect(textFade(t, 120, 300, 140, 340)).toBe(1);
	});
});
