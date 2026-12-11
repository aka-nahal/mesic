// The visualizer's signal: the spectrum timeline (or a gentle ambient stand-in) sampled at the
// playback position and smoothed into what the styles draw. Port of signal.dart. No allocation
// per frame: every buffer is preallocated.
//
// Photosensitivity: every large-area brightness input goes through `glow` (slow attack, slope
// limited to 2/s); `beat` fires at most 3.5 times a second and only drives small areas; calm
// mode (the setting, or the system asking for less motion) drops beats entirely.
import { BANDS, type Spectrum } from './spectrum';

/** A small seeded random generator (mulberry32), so a song's ambient look is always the same. */
export function seeded(seed: number): () => number {
	let a = seed >>> 0;
	return () => {
		a = (a + 0x6d2b79f5) >>> 0;
		let t = a;
		t = Math.imul(t ^ (t >>> 15), t | 1);
		t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
		return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
	};
}

const TAU = Math.PI * 2;
const clamp01 = (v: number) => (v < 0 ? 0 : v > 1 ? 1 : v);

/**
 * A slow, deterministic stand-in for songs without an analysis: each band drifts on two sines
 * (0.05-0.25 Hz) and the whole thing breathes at 0.2 Hz, at about a third of live strength.
 * It never fakes beats.
 */
export class AmbientSignal {
	static readonly amplitude = 0.35;
	private f1 = new Float32Array(BANDS);
	private f2 = new Float32Array(BANDS);
	private p1 = new Float32Array(BANDS);
	private p2 = new Float32Array(BANDS);
	private base = new Float32Array(BANDS);

	constructor(seed: number) {
		const r = seeded(seed * 7919 + 104729);
		for (let b = 0; b < BANDS; b++) {
			this.f1[b] = 0.05 + r() * 0.2;
			this.f2[b] = 0.05 + r() * 0.2;
			this.p1[b] = r() * TAU;
			this.p2[b] = r() * TAU;
			this.base[b] = 0.78 - 0.34 * (b / (BANDS - 1)) + 0.12 * (r() - 0.5);
		}
	}

	sample(t: number, bands: Float32Array, extra: Float32Array) {
		const breath = 0.5 + 0.5 * Math.sin(TAU * 0.2 * t);
		const a = AmbientSignal.amplitude;
		for (let b = 0; b < BANDS; b++) {
			const wave = 0.6 + 0.24 * Math.sin(TAU * this.f1[b] * t + this.p1[b]) + 0.16 * Math.sin(TAU * this.f2[b] * t + this.p2[b]);
			bands[b] = clamp01(a * this.base[b] * wave * (0.78 + 0.22 * breath));
		}
		extra[0] = a * (0.72 + 0.28 * breath);
		extra[1] = 0;
	}
}

interface Source {
	id: number;
	ambient: AmbientSignal;
	data: Spectrum | null;
	/** 0 = ambient, 1 = live data (cross-fades when data arrives mid-song). */
	mix: number;
}

const easeInOut = (t: number) => (t < 0.5 ? 2 * t * t : 1 - Math.pow(-2 * t + 2, 2) / 2);

export class VisualizerEngine {
	/** Reduce motion: slower response, half the amplitude, no beats, half-speed styles. */
	calm: boolean;
	/** A still frame for thumbnails (style picker, settings): `tick` does nothing. */
	preview = false;

	// ---- What styles read ----
	/** 32 smoothed bands, lows first, 0..1. */
	readonly bands = new Float32Array(BANDS);
	bass = 0;
	mid = 0;
	treble = 0;
	/** Smoothed loudness 0..1. */
	level = 0;
	/** 1 on a detected beat, decaying (τ 160 ms). Small areas only. */
	beat = 0;
	/** Beats detected since the engine started (tests). */
	beats = 0;
	/** Slow, slope-limited loudness for anything that brightens a large area. */
	glow = 0;
	/** Animation seconds (slows to a stop on pause; half speed when calm). */
	time = 0;
	/** Real seconds ticked (never slows): physics such as falling peak caps. */
	clock = 0;
	/** The current song's analysis is in use (false: ambient). */
	live = false;
	/** The server has no analysis for the current song (it plays the ambient look). */
	missing = false;
	/** Nothing moves (paused and fully settled): the view stops its frame loop. */
	idle = true;

	private cur: Source | null = null;
	private prev: Source | null = null;
	private prevPos = 0;
	private blend = 1;
	private blendDur = 0.35;
	private gate = 0;
	private lastPos = 0;
	private sinceTrack = 0;
	private onMean = 0;
	private onVar = 0;
	private sinceBeat = 10;
	private target = new Float32Array(BANDS);
	private targetX = new Float32Array(2);
	private amb = new Float32Array(BANDS);
	private ambX = new Float32Array(2);
	private old = new Float32Array(BANDS);
	private oldX = new Float32Array(2);

	constructor(o: { calm?: boolean } = {}) {
		this.calm = !!o.calm;
	}

	/** A fixed, pleasant frame for thumbnails. */
	static preview(): VisualizerEngine {
		const e = new VisualizerEngine();
		for (let b = 0; b < BANDS; b++) {
			const x = b / (BANDS - 1);
			e.bands[b] = Math.min(1, Math.max(0.05, 0.82 - 0.45 * x + 0.16 * Math.sin(x * 11) + 0.08 * Math.cos(x * 23)));
		}
		e.means();
		e.level = 0.62;
		e.glow = 0.55;
		e.time = 2.4;
		e.live = true;
		e.idle = false;
		e.preview = true;
		return e;
	}

	get trackId(): number | null {
		return this.cur?.id ?? null;
	}

	/** A new current song; the old one's look fades out over `blend` seconds. */
	setTrack(id: number | null, data: Spectrum | null = null, blend = 0.35) {
		if (id === (this.cur?.id ?? null)) {
			if (id !== null && data) this.setData(id, data);
			return;
		}
		if (this.cur && this.gate > 0) {
			this.prev = this.cur;
			this.prevPos = this.lastPos;
			this.blend = 0;
			this.blendDur = Math.max(0.05, blend);
		} else {
			this.prev = null;
			this.blend = 1;
		}
		this.cur = id === null ? null : { id, ambient: new AmbientSignal(id), data, mix: data ? 1 : 0 };
		this.live = !!data;
		this.missing = false;
		this.sinceTrack = 0;
		this.onMean = this.onVar = 0;
		if (id !== null) this.idle = false;
	}

	/** The current song's analysis arrived (`data`) or turned out not to exist (null). */
	setData(id: number, data: Spectrum | null) {
		const cur = this.cur;
		if (!cur || cur.id !== id) return;
		if (!data) {
			this.missing = cur.data === null;
			return;
		}
		if (cur.data === data) return;
		cur.data = data;
		// Right at the start there's nothing to fade from.
		if (this.sinceTrack < 0.25) cur.mix = 1;
		this.live = true;
		this.missing = false;
		this.idle = false;
	}

	/** Advance by `dt` seconds with the player at `position` seconds. */
	tick(dt: number, position: number, playing: boolean) {
		if (this.preview) return;
		if (!Number.isFinite(dt) || dt < 0) dt = 0;
		if (dt > 0.1) dt = 0.1;
		this.sinceTrack += dt;
		this.clock += dt;
		this.lastPos = position;
		this.gate = playing && this.cur ? Math.min(1, this.gate + dt / 0.15) : Math.max(0, this.gate - dt / 0.6);
		this.time += dt * (this.calm ? 0.5 : 1) * (0.15 + 0.85 * this.gate);

		const onset = this.sampleTarget(position, dt);
		const amp = this.gate * (this.calm ? 0.5 : 1);
		const attack = this.calm ? 0.25 : 0.035;
		// Paused: everything settles within about 600 ms (then the loop stops).
		const release = !playing ? 0.12 : this.calm ? 0.6 : 0.18;
		const ka = 1 - Math.exp(-dt / attack);
		const kr = 1 - Math.exp(-dt / release);
		let peak = 0;
		for (let b = 0; b < BANDS; b++) {
			const t = this.target[b] * amp;
			const v = this.bands[b];
			const nv = v + (t - v) * (t > v ? ka : kr);
			this.bands[b] = nv;
			if (nv > peak) peak = nv;
		}
		this.means();
		const lt = this.targetX[0] * amp;
		this.level += (lt - this.level) * (lt > this.level ? ka : kr);

		// Glow: slow attack and release, then a hard slope limit.
		const gk = lt > this.glow ? 1 - Math.exp(-dt / 0.15) : 1 - Math.exp(-dt / (playing ? 0.5 : 0.2));
		const step = Math.min(2 * dt, Math.max(-2 * dt, (lt - this.glow) * gk));
		this.glow = clamp01(this.glow + step);

		this.detectBeat(onset * this.gate, dt);

		const settled = !playing && this.gate === 0 && peak < 0.003 && this.level < 0.003 && this.glow < 0.003 && this.beat < 0.003;
		if (settled) {
			this.bands.fill(0);
			this.bass = this.mid = this.treble = this.level = this.glow = this.beat = 0;
		}
		this.idle = settled;
	}

	/** Jump straight to the look at `position` (still frames under reduced motion). */
	snapTo(position: number, playing: boolean) {
		this.lastPos = position;
		this.gate = playing && this.cur ? 1 : 0;
		this.sampleTarget(position, 1);
		const amp = this.gate * (this.calm ? 0.5 : 1);
		for (let b = 0; b < BANDS; b++) this.bands[b] = this.target[b] * amp;
		this.means();
		this.level = this.glow = this.targetX[0] * amp;
		this.beat = 0;
		this.prev = null;
		this.idle = true;
	}

	/** Fills the targets for `position`; returns the current song's onset. */
	private sampleTarget(position: number, dt: number): number {
		const cur = this.cur;
		let onset = 0;
		if (!cur) {
			this.target.fill(0);
			this.targetX[0] = 0;
		} else {
			cur.ambient.sample(position, this.amb, this.ambX);
			const data = cur.data;
			if (!data) {
				this.target.set(this.amb);
				this.targetX[0] = this.ambX[0];
			} else {
				cur.mix = Math.min(1, cur.mix + dt / 0.6);
				const m = cur.mix;
				data.sample(position, this.target, this.targetX);
				for (let b = 0; b < BANDS; b++) this.target[b] = this.amb[b] + (this.target[b] - this.amb[b]) * m;
				this.targetX[0] = this.ambX[0] + (this.targetX[0] - this.ambX[0]) * m;
				onset = this.targetX[1] * m;
			}
		}
		const prev = this.prev;
		if (prev) {
			this.prevPos += dt;
			this.blend += dt / this.blendDur;
			if (this.blend >= 1) this.prev = null;
			else {
				if (prev.data && prev.mix >= 1) prev.data.sample(this.prevPos, this.old, this.oldX);
				else prev.ambient.sample(this.prevPos, this.old, this.oldX);
				const k = easeInOut(this.blend);
				for (let b = 0; b < BANDS; b++) this.target[b] = this.old[b] + (this.target[b] - this.old[b]) * k;
				this.targetX[0] = this.oldX[0] + (this.targetX[0] - this.oldX[0]) * k;
			}
		}
		return onset;
	}

	private detectBeat(onset: number, dt: number) {
		this.sinceBeat += dt;
		const std = Math.sqrt(this.onVar);
		if (!this.calm && onset > this.onMean + 1.4 * std && onset > 0.25 && this.sinceBeat >= 0.28) {
			this.beat = 1;
			this.beats++;
			this.sinceBeat = 0;
		} else {
			this.beat *= Math.exp(-dt / 0.16);
			if (this.calm) this.beat = 0;
		}
		// Exponentially weighted mean and variance over about 1.5 s.
		const a = 1 - Math.exp(-dt / 1.5);
		const d = onset - this.onMean;
		this.onMean += a * d;
		this.onVar = (1 - a) * (this.onVar + a * d * d);
	}

	private means() {
		const b = this.bands;
		let s = 0;
		for (let i = 0; i <= 5; i++) s += b[i];
		this.bass = s / 6;
		s = 0;
		for (let i = 6; i <= 19; i++) s += b[i];
		this.mid = s / 14;
		s = 0;
		for (let i = 20; i <= 31; i++) s += b[i];
		this.treble = s / 12;
	}
}

/** Catmull-Rom interpolation of `values` at fractional index `x` (clamped to the ends, 0..1). */
export function catmullRom(values: Float32Array, x: number): number {
	const n = values.length;
	if (!n) return 0;
	if (x <= 0) return values[0];
	if (x >= n - 1) return values[n - 1];
	const i = Math.floor(x);
	const t = x - i;
	const p0 = values[i > 0 ? i - 1 : 0];
	const p1 = values[i];
	const p2 = values[i + 1];
	const p3 = values[i + 2 < n ? i + 2 : n - 1];
	const t2 = t * t;
	const t3 = t2 * t;
	const v = 0.5 * (2 * p1 + (-p0 + p2) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 + (-p0 + 3 * p1 - 3 * p2 + p3) * t3);
	return v < 0 ? 0 : v > 1 ? 1 : v;
}
