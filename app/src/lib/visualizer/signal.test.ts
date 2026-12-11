import { describe, expect, it } from 'vitest';
import { AmbientSignal, VisualizerEngine, catmullRom } from './signal';
import { parseSpectrum } from './spectrum';
import { makeSpectrum } from './testutil';

const DT = 1 / 60;
const run = (e: VisualizerEngine, seconds: number, from: number, playing = true) => {
	let t = from;
	for (let i = 0; i < seconds / DT; i++) e.tick(DT, (t += DT), playing);
	return t;
};

describe('VisualizerEngine', () => {
	it('follows live data and reports it', () => {
		const e = new VisualizerEngine();
		e.setTrack(1, parseSpectrum(makeSpectrum(500, (_f, s) => (s < 6 ? 230 : 60))));
		run(e, 1, 0);
		expect(e.live).toBe(true);
		expect(e.bass).toBeGreaterThan(0.8);
		expect(e.treble).toBeLessThan(0.3);
	});

	it('plays the ambient look without data and marks it missing', () => {
		const e = new VisualizerEngine();
		e.setTrack(3);
		e.setData(3, null);
		run(e, 1, 0);
		expect(e.missing).toBe(true);
		expect(e.live).toBe(false);
		expect(e.level).toBeGreaterThan(0.1);
		expect(e.level).toBeLessThan(0.4);
		expect(e.beats).toBe(0);
	});

	it('settles to idle after a pause', () => {
		const e = new VisualizerEngine();
		e.setTrack(1, parseSpectrum(makeSpectrum(500, () => 200)));
		const t = run(e, 1, 0);
		run(e, 2, t, false);
		expect(e.idle).toBe(true);
		expect(e.level).toBe(0);
	});

	it('the ambient signal is the same for the same song', () => {
		const a = new Float32Array(32);
		const b = new Float32Array(32);
		new AmbientSignal(42).sample(3.3, a, new Float32Array(2));
		new AmbientSignal(42).sample(3.3, b, new Float32Array(2));
		expect([...a]).toEqual([...b]);
	});

	it('catmullRom passes through the points', () => {
		const v = new Float32Array([0, 0.5, 1, 0.5]);
		expect(catmullRom(v, 1)).toBeCloseTo(0.5);
		expect(catmullRom(v, -1)).toBe(0);
		expect(catmullRom(v, 9)).toBe(0.5);
	});
});
