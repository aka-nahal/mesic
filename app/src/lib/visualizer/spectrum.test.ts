import { afterEach, describe, expect, it } from 'vitest';
import { BANDS, frameAt, loadSpectrum, parseSpectrum, resetSpectrumCache, setSpectrumFetcher, spectrumMissing } from './spectrum';
import { makeSpectrum } from './testutil';

afterEach(() => {
	setSpectrumFetcher(null);
	resetSpectrumCache();
});

describe('parseSpectrum', () => {
	it('reads the header', () => {
		const s = parseSpectrum(makeSpectrum(100, () => 0));
		expect(s.fps).toBe(25);
		expect(s.frames).toBe(100);
		expect(s.duration).toBe(4);
	});

	it('rejects bad magic, version, layout and length', () => {
		const good = makeSpectrum(4, () => 0);
		const bad = (mut: (b: Uint8Array) => void, buf = good.slice(0)) => {
			mut(new Uint8Array(buf));
			return () => parseSpectrum(buf);
		};
		expect(bad((b) => (b[0] = 0x4e))).toThrow(/magic/);
		expect(bad((b) => (b[4] = 2))).toThrow(/version/);
		expect(bad((b) => (b[5] = 16))).toThrow(/layout/);
		expect(() => parseSpectrum(good.slice(0, good.byteLength - 1))).toThrow(/length/);
		expect(() => parseSpectrum(new ArrayBuffer(10))).toThrow(/short/);
	});

	it('interpolates between frames and holds the ends', () => {
		const s = parseSpectrum(makeSpectrum(3, (f, slot) => (slot === 0 ? f * 100 : slot === 33 ? 255 : 0)));
		const bands = new Float32Array(BANDS);
		const extra = new Float32Array(2);
		s.sample(0.02, bands, extra); // half way from frame 0 to 1
		expect(bands[0]).toBeCloseTo(50 / 255, 5);
		expect(extra[1]).toBeCloseTo(1, 5);
		s.sample(-3, bands, extra);
		expect(bands[0]).toBe(0);
		s.sample(99, bands, extra);
		expect(bands[0]).toBeCloseTo(200 / 255, 5);
	});

	it('seeking to 1:00 samples frame 1500', () => {
		const s = parseSpectrum(makeSpectrum(2000, (f, slot) => (slot === 0 ? f % 256 : 0)));
		expect(frameAt(s, 60)).toBe(1500);
		const bands = new Float32Array(BANDS);
		s.sample(60, bands, new Float32Array(2));
		expect(Math.round(bands[0] * 255)).toBe(1500 % 256);
	});
});

describe('loadSpectrum', () => {
	it('fetches once, caches, and remembers a 404', async () => {
		const calls: string[] = [];
		setSpectrumFetcher(async (url) => {
			calls.push(url);
			if (url.includes('/7/')) return new Response('nope', { status: 404 });
			return new Response(makeSpectrum(10, () => 1));
		});
		const [a, b] = await Promise.all([loadSpectrum(1), loadSpectrum(1)]);
		expect(a).not.toBeNull();
		expect(a).toBe(b);
		expect(await loadSpectrum(1)).toBe(a);
		expect(calls).toEqual(['/api/v1/tracks/1/spectrum']);
		expect(await loadSpectrum(7)).toBeNull();
		expect(spectrumMissing(7)).toBe(true);
		expect(await loadSpectrum(7)).toBeNull();
		expect(calls.length).toBe(2);
	});

	it('keeps four parsed spectra', async () => {
		let n = 0;
		setSpectrumFetcher(async () => {
			n++;
			return new Response(makeSpectrum(2, () => 0));
		});
		for (const id of [1, 2, 3, 4, 5]) await loadSpectrum(id);
		await loadSpectrum(5);
		expect(n).toBe(5);
		await loadSpectrum(1);
		expect(n).toBe(6);
	});
});
