import { describe, expect, it } from 'vitest';
import { NO_INSETS, computeStage, height, modeFor, overlaps, width } from './geometry';

describe('modeFor', () => {
	it('picks the mode by shape', () => {
		expect(modeFor(390, 844)).toBe('phonePortrait');
		expect(modeFor(844, 390)).toBe('phoneLandscape');
		expect(modeFor(800, 700)).toBe('compact');
		expect(modeFor(1920, 1080)).toBe('cinema');
		expect(modeFor(3440, 1440)).toBe('ultrawide');
	});
});

describe('computeStage', () => {
	it('cinema without lyrics centres art and title above the dock', () => {
		const g = computeStage(1920, 1080, NO_INSETS, { lyricsFocus: false, hasSide: false });
		expect(g.centered).toBe(true);
		expect(width(g.art)).toBeCloseTo(height(g.art), 6);
		expect(g.meta.t).toBeGreaterThan(g.art.b);
		expect(g.meta.b).toBeLessThanOrEqual(g.dock.t);
		expect(g.titleSize).toBeCloseTo(53.76);
		expect(g.lyricSize).toBeCloseTo(42.24);
		expect(height(g.dock)).toBe(112);
		expect(g.phoneDock).toBe(false);
	});

	it('cinema with lyrics puts them in the right half', () => {
		const g = computeStage(1920, 1080, NO_INSETS, { lyricsFocus: false, hasSide: true });
		expect(g.side).toBeDefined();
		expect(g.side!.l).toBeGreaterThan(g.art.r);
		expect(g.centered).toBe(false);
	});

	it('lyrics focus shrinks the art', () => {
		const g = computeStage(1920, 1080, NO_INSETS, { lyricsFocus: true, hasSide: true });
		expect(g.focus).toBe(true);
		expect(width(g.art)).toBe(120);
		expect(overlaps(g.side!, g.meta)).toBe(false);
	});

	it('phone portrait stacks art, meta and a two-row dock without overlap', () => {
		const g = computeStage(390, 844, { top: 47, right: 0, bottom: 34, left: 0 }, { lyricsFocus: false, hasSide: false });
		expect(g.mode).toBe('phonePortrait');
		expect(g.phoneDock).toBe(true);
		expect(height(g.dock)).toBe(176);
		expect(overlaps(g.art, g.meta)).toBe(false);
		expect(g.meta.b).toBeLessThanOrEqual(g.dock.t);
		expect(g.art.t).toBeGreaterThanOrEqual(g.topBar!.b);
		expect(g.titleSize).toBeLessThanOrEqual(32);
	});

	it('phone landscape puts the art left and has no top bar', () => {
		const g = computeStage(844, 390, NO_INSETS, { lyricsFocus: false, hasSide: false });
		expect(g.topBar).toBeUndefined();
		expect(g.dock.l).toBeGreaterThan(g.art.r);
	});

	it('ultrawide with two panels uses three columns', () => {
		const g = computeStage(3440, 1440, NO_INSETS, { lyricsFocus: false, hasSide: true, twoPanels: true });
		expect(g.side2).toBeDefined();
		expect(g.side2!.l).toBeGreaterThan(g.side!.l);
	});
});
