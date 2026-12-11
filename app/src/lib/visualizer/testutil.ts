// Synthetic spectra for the visualizer tests.
import { BANDS, EXTRA, FRAME_BYTES, HEADER_BYTES } from './spectrum';

/** An MSPC v1 body with `frames` frames; `fill(frame, slot)` gives each byte (slot 32 = level, 33 = onset). */
export function makeSpectrum(frames: number, fill: (frame: number, slot: number) => number, o: { rate?: number; hop?: number } = {}): ArrayBuffer {
	const buf = new ArrayBuffer(HEADER_BYTES + frames * FRAME_BYTES);
	const b = new Uint8Array(buf);
	b.set([0x4d, 0x53, 0x50, 0x43, 1, BANDS, EXTRA, 0]);
	const v = new DataView(buf);
	v.setUint32(8, o.rate ?? 44100, true);
	v.setUint32(12, o.hop ?? 1764, true);
	v.setUint32(16, frames, true);
	v.setFloat32(20, -60, true);
	for (let f = 0; f < frames; f++) for (let s = 0; s < FRAME_BYTES; s++) b[HEADER_BYTES + f * FRAME_BYTES + s] = Math.max(0, Math.min(255, Math.round(fill(f, s))));
	return buf;
}
