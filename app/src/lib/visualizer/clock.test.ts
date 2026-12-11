import { describe, expect, it } from 'vitest';
import { PlaybackClock } from './clock';
import { parseSpectrum, frameAt } from './spectrum';
import { makeSpectrum } from './testutil';

function fake() {
	let t = 0;
	const clock = new PlaybackClock(() => t);
	return { clock, advance: (s: number) => (t += s) };
}

describe('PlaybackClock', () => {
	it('runs on between coarse readings', () => {
		const { clock, advance } = fake();
		clock.update(10, { playing: true });
		advance(0.1);
		expect(clock.now()).toBeCloseTo(10.1, 5);
	});

	it('stays smooth when read every frame from a clock that steps every 250 ms', () => {
		const { clock, advance } = fake();
		let worst = 0;
		for (let f = 0; f <= 600; f++) {
			const real = f / 60;
			const reading = Math.floor(real / 0.25) * 0.25; // Firefox-like currentTime
			clock.update(reading, { playing: true });
			if (f > 30) worst = Math.max(worst, Math.abs(clock.now() - real));
			advance(1 / 60);
		}
		expect(worst).toBeLessThan(0.02);
	});

	it('slews a small error and snaps a seek', () => {
		const { clock, advance } = fake();
		clock.update(10, { playing: true });
		advance(0.25);
		clock.update(10.35, { playing: true }); // 100 ms ahead of the prediction
		expect(clock.now()).toBeCloseTo(10.25 + 0.1 * 0.2, 5);
		clock.update(60, { playing: true });
		expect(clock.now()).toBe(60);
	});

	it('holds still while paused and follows the rate', () => {
		const { clock, advance } = fake();
		clock.update(5, { playing: false });
		advance(2);
		expect(clock.now()).toBe(5);
		clock.update(5, { playing: true, rate: 2 });
		advance(1);
		expect(clock.now()).toBeCloseTo(7, 5);
	});

	it('clamps to the duration and resets for a new track', () => {
		const { clock, advance } = fake();
		clock.update(19.9, { playing: true, duration: 20 });
		advance(5);
		expect(clock.now()).toBe(20);
		clock.reset();
		advance(3);
		expect(clock.now()).toBe(0);
	});

	it('a seek to 1:00 lands the visualizer on frame 1500', () => {
		const { clock, advance } = fake();
		const s = parseSpectrum(makeSpectrum(3000, () => 0));
		clock.update(12, { playing: true });
		advance(0.04);
		clock.update(60, { playing: true });
		expect(frameAt(s, clock.now())).toBe(1500);
	});
});
