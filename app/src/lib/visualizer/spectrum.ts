// A song's spectrum timeline as the server analyses it ("MSPC" v1, little-endian), the same
// format the app reads (client/lib/core/visualizer/spectrum.dart):
//
//   0  "MSPC" · 4 version (1) · 5 bands (32) · 6 extra (2: level, onset) · 7 reserved
//   8  rate u32 · 12 hop u32 (samples per frame) · 16 frames u32 · 20 ref_db f32
//   24 frames × (bands + extra) bytes
//
// The visualizer indexes it by the audio element's position, so seeking, pausing and the
// playback rate are followed for free.
import { apiPath } from '../web/http';

export const HEADER_BYTES = 24;
export const BANDS = 32;
export const EXTRA = 2;
export const FRAME_BYTES = BANDS + EXTRA;

export interface Spectrum {
	rate: number;
	hop: number;
	/** Frames per second (rate / hop, 25 for the server's hop). */
	fps: number;
	frames: number;
	/** Length in seconds. */
	duration: number;
	/** Fills `bandsOut` (32) and `extraOut` (level, onset) with 0..1 values at `seconds`. */
	sample(seconds: number, bandsOut: Float32Array, extraOut: Float32Array): void;
}

/** Validates and wraps a spectrum body; throws for anything else. */
export function parseSpectrum(buf: ArrayBuffer): Spectrum {
	const bytes = new Uint8Array(buf);
	if (bytes.length < HEADER_BYTES) throw new Error('Spectrum: too short');
	if (bytes[0] !== 0x4d || bytes[1] !== 0x53 || bytes[2] !== 0x50 || bytes[3] !== 0x43) throw new Error('Spectrum: bad magic');
	if (bytes[4] !== 1) throw new Error(`Spectrum: version ${bytes[4]}`);
	if (bytes[5] !== BANDS || bytes[6] !== EXTRA) throw new Error('Spectrum: unexpected layout');
	const v = new DataView(buf, 0, HEADER_BYTES);
	const rate = v.getUint32(8, true);
	const hop = v.getUint32(12, true);
	const frames = v.getUint32(16, true);
	if (!rate || !hop) throw new Error('Spectrum: bad rate');
	if (bytes.length !== HEADER_BYTES + frames * FRAME_BYTES) throw new Error('Spectrum: bad length');
	const data = bytes.subarray(HEADER_BYTES);
	const fps = rate / hop;
	const K = 1 / 255;
	return {
		rate,
		hop,
		fps,
		frames,
		duration: frames / fps,
		sample(seconds, bandsOut, extraOut) {
			if (!frames) {
				bandsOut.fill(0);
				extraOut.fill(0);
				return;
			}
			let f = Number.isFinite(seconds) ? seconds * fps : 0;
			const last = frames - 1;
			if (f < 0) f = 0;
			if (f > last) f = last;
			const i0 = Math.floor(f);
			const i1 = i0 < last ? i0 + 1 : last;
			const t = f - i0;
			const a = i0 * FRAME_BYTES;
			const b = i1 * FRAME_BYTES;
			const nb = Math.min(bandsOut.length, BANDS);
			for (let i = 0; i < nb; i++) {
				const x = data[a + i];
				bandsOut[i] = (x + (data[b + i] - x) * t) * K;
			}
			const ne = Math.min(extraOut.length, EXTRA);
			for (let i = 0; i < ne; i++) {
				const x = data[a + BANDS + i];
				extraOut[i] = (x + (data[b + BANDS + i] - x) * t) * K;
			}
		}
	};
}

/** The frame index sampled at `seconds` (tests, debugging). */
export const frameAt = (s: Spectrum, seconds: number) => Math.min(s.frames - 1, Math.max(0, Math.floor(seconds * s.fps)));

// ---------- loading ----------
const LRU = 4;
/** The server builds a spectrum on first request (up to a minute): wait a little longer. */
const GIVE_UP_MS = 70_000;
const parsed = new Map<number, Spectrum>();
const inflight = new Map<number, { p: Promise<Spectrum | null>; ctl: AbortController }>();
/** Tracks without a spectrum this session (404, a bad body, a timeout): not asked again. */
const failed = new Set<number>();

export type Fetcher = (url: string, init: RequestInit) => Promise<Response>;
let fetcher: Fetcher = (u, i) => fetch(u, i);
/** Swap the network for tests. */
export const setSpectrumFetcher = (f: Fetcher | null) => void (fetcher = f ?? ((u, i) => fetch(u, i)));
/** Forget everything (tests). */
export function resetSpectrumCache() {
	for (const { ctl } of inflight.values()) ctl.abort();
	parsed.clear();
	inflight.clear();
	failed.clear();
}

/** A spectrum already loaded (no request). */
export function cachedSpectrum(id: number): Spectrum | null {
	const s = parsed.get(id);
	if (!s) return null;
	parsed.delete(id);
	parsed.set(id, s);
	return s;
}

/** The track has no spectrum this session (don't wait for one). */
export const spectrumMissing = (id: number) => failed.has(id);

/**
 * The spectrum of track `id`, or null when it has none (404, network, still building after
 * 70 s). Cached (4 parsed), de-duplicated; the browser's HTTP cache keeps the bytes for a week.
 */
export function loadSpectrum(id: number): Promise<Spectrum | null> {
	const hit = cachedSpectrum(id);
	if (hit) return Promise.resolve(hit);
	if (failed.has(id)) return Promise.resolve(null);
	const cur = inflight.get(id);
	if (cur) return cur.p;
	const ctl = new AbortController();
	let timedOut = false;
	const timer = setTimeout(() => {
		timedOut = true;
		ctl.abort();
	}, GIVE_UP_MS);
	const p = (async () => {
		try {
			const res = await fetcher(apiPath(`tracks/${id}/spectrum`), { credentials: 'same-origin', signal: ctl.signal });
			if (!res.ok) throw new Error(String(res.status));
			const s = parseSpectrum(await res.arrayBuffer());
			parsed.set(id, s);
			while (parsed.size > LRU) parsed.delete(parsed.keys().next().value!);
			return s;
		} catch {
			// Aborted because nobody wants it any more: may be asked again later.
			if (!ctl.signal.aborted || timedOut) failed.add(id);
			return null;
		} finally {
			clearTimeout(timer);
			inflight.delete(id);
		}
	})();
	inflight.set(id, { p, ctl });
	return p;
}

/** Stop loading every spectrum except `keep` (the track changed). */
export function abortSpectraExcept(keep: (number | null | undefined)[]) {
	for (const [id, { ctl }] of inflight) if (!keep.includes(id)) ctl.abort();
}
