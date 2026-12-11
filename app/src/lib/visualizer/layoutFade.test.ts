import { describe, expect, it } from 'vitest';
import { LAYOUT_FADE, LayoutFade, sameLayout } from './layoutFade';
import type { StageLayout } from './styles/common';

const L = (x: number, text = 1, intensity = 1): StageLayout => ({
	focus: { l: x, t: 100, r: x + 300, b: 400 },
	avoid: null,
	bounds: { l: 0, t: 0, r: 1000, b: 800 },
	text: Array.from({ length: text }, (_, i) => ({ l: 0, t: i * 50, r: 100, b: i * 50 + 40 })),
	intensity
});

describe('LayoutFade', () => {
	it('treats equal values as the same layout', () => {
		expect(sameLayout(L(10), L(10))).toBe(true);
		expect(sameLayout(L(10), L(20))).toBe(false);
		expect(sameLayout(L(10, 1), L(10, 2))).toBe(false);
		expect(sameLayout(L(10, 1, 1), L(10, 1, 0.55))).toBe(false);
	});

	it('shows the first layout at once and ignores re-derived copies', () => {
		const f = new LayoutFade();
		f.set(L(10));
		expect(f.step(0.016).intensity).toBe(1);
		f.set(L(10));
		expect(f.busy).toBe(false);
	});

	it('dims out, swaps, and comes back up without a fast change', () => {
		const f = new LayoutFade();
		f.set(L(10));
		f.step(0.016);
		f.set(L(500, 2));
		const dt = 1 / 60;
		const seen: number[] = [];
		let swappedAt = -1;
		for (let i = 0; i < 240; i++) {
			const out = f.step(dt);
			seen.push(out.intensity);
			if (swappedAt < 0 && out.focus?.l === 500) swappedAt = i;
		}
		expect(swappedAt).toBeGreaterThan(Math.floor(LAYOUT_FADE * 60) - 3);
		expect(seen.at(-1)).toBe(1);
		expect(f.busy).toBe(false);
		// Within any third of a second the intensity moves by under 40 % of its range.
		for (let i = 0; i + 20 < seen.length; i++) expect(Math.abs(seen[i + 20] - seen[i])).toBeLessThan(0.4);
	});

	it('swaps at once on a resize', () => {
		const f = new LayoutFade();
		f.set(L(10));
		f.set(L(40), true);
		const out = f.step(0.016);
		expect(out.focus?.l).toBe(40);
		expect(out.intensity).toBe(1);
	});

	it('keeps the focus intensity of the shown layout', () => {
		const f = new LayoutFade();
		f.set(L(10, 1, 0.55));
		expect(f.step(0.016).intensity).toBeCloseTo(0.55);
	});
});
