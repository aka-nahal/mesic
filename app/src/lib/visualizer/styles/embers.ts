// Embers: glowing sparks rising from the bottom of the stage, thickest around the artwork.
// Loudness sets how many rise, the mids how fast, the highs add tiny bright sparks and a beat lets
// out a small burst (none in calm). One pooled particle set in typed arrays; drawn as one path per
// colour per pass (a soft halo, then the core): six fills a frame. Port of embers_painter.dart.
import type { VisualColors } from '../../palette';
import { seeded, type VisualizerEngine } from '../signal';
import { focusIn, textFade, type Painter, type StageLayout } from './common';
import type { Rect } from '../geometry';

const SIZES = [2.4, 3.8, 5.6];

export class EmbersStyle implements Painter {
	readonly style = 'embers' as const;
	readonly settled = true;
	readonly capacity: number;
	private xs: Float32Array;
	private ys: Float32Array;
	private vx: Float32Array;
	private vy: Float32Array;
	private life: Float32Array;
	private max: Float32Array;
	private size: Float32Array;
	private phase: Float32Array;
	private kind: Uint8Array; // 0 primary, 1 secondary, 2 spark
	/** Particles alive. */
	n = 0;
	private spawn = 0;
	private sparks = 0;
	private beatLatch = false;
	private warmed = false;
	private lastTime = NaN;
	private rng = seeded(7);

	constructor(capacity = 360) {
		this.capacity = capacity;
		this.xs = new Float32Array(capacity);
		this.ys = new Float32Array(capacity);
		this.vx = new Float32Array(capacity);
		this.vy = new Float32Array(capacity);
		this.life = new Float32Array(capacity);
		this.max = new Float32Array(capacity);
		this.size = new Float32Array(capacity);
		this.phase = new Float32Array(capacity);
		this.kind = new Uint8Array(capacity);
	}

	private emit(w: number, h: number, f: Rect, speed = 1, spark = false) {
		if (this.n >= this.capacity) return;
		const i = this.n++;
		const r = this.rng;
		// Most rise around the artwork, the rest anywhere along the bottom.
		if (r() < 0.6) {
			const g = (r() + r() + r() - 1.5) / 1.5;
			this.xs[i] = (f.l + f.r) / 2 + g * w * 0.35;
		} else this.xs[i] = r() * w;
		// A quarter fade in mid-air over the lower two thirds, so the field fills the stage.
		this.ys[i] = !spark && r() < 0.25 ? h * (0.35 + r() * 0.65) : h + 8 + r() * 24;
		this.vx[i] = (r() - 0.5) * 16;
		this.vy[i] = (0.05 + r() * 0.11) * h * speed * (spark ? 1.6 : 1);
		this.max[i] = this.life[i] = spark ? 1.2 + r() * 1.4 : 3 + r() * 3.5;
		this.size[i] = spark ? 1.6 : SIZES[Math.floor(r() * 3)] * (0.85 + r() * 0.3);
		this.phase[i] = r() * Math.PI * 2;
		this.kind[i] = spark ? 2 : r() < 0.62 ? 0 : 1;
	}

	private step(w: number, h: number, f: Rect, e: VisualizerEngine, dt: number) {
		const calm = e.calm;
		this.spawn += (20 + 140 * e.level) * dt * (calm ? 0.6 : 1);
		while (this.spawn >= 1) {
			this.spawn -= 1;
			this.emit(w, h, f);
		}
		if (e.treble > 0.3) {
			this.sparks += (e.treble - 0.3) * 40 * dt;
			while (this.sparks >= 1) {
				this.sparks -= 1;
				this.emit(w, h, f, 1, true);
			}
		}
		if (!calm && e.beat > 0.95 && !this.beatLatch) for (let k = 0; k < 24; k++) this.emit(w, h, f, 1.3);
		this.beatLatch = e.beat > 0.95;
		const rise = 0.6 + e.mid;
		const t = e.time;
		let i = 0;
		while (i < this.n) {
			this.life[i] -= dt;
			if (this.life[i] <= 0 || this.ys[i] < -20) {
				const last = --this.n;
				if (i !== last) {
					this.xs[i] = this.xs[last];
					this.ys[i] = this.ys[last];
					this.vx[i] = this.vx[last];
					this.vy[i] = this.vy[last];
					this.life[i] = this.life[last];
					this.max[i] = this.max[last];
					this.size[i] = this.size[last];
					this.phase[i] = this.phase[last];
					this.kind[i] = this.kind[last];
				}
				continue;
			}
			const sway = Math.sin(t * 0.9 + this.phase[i]) * 14 + Math.sin(t * 2.3 + this.phase[i] * 1.7) * 6;
			this.xs[i] += (this.vx[i] + sway) * dt;
			this.ys[i] -= this.vy[i] * rise * dt;
			i++;
		}
	}

	paint(ctx: CanvasRenderingContext2D, w: number, h: number, e: VisualizerEngine, c: VisualColors, l: StageLayout) {
		if (w <= 0 || h <= 0) return;
		const f = focusIn(l, w, h);
		let dt = Number.isNaN(this.lastTime) ? 0 : Math.min(0.1, Math.max(0, e.time - this.lastTime));
		this.lastTime = e.time;
		if (!this.warmed) {
			this.warmed = true;
			// Start mid-flight (and give thumbnails a full field) rather than from an empty stage.
			for (let k = 0; k < 90; k++) this.step(w, h, f, e, 1 / 30);
			dt = 0;
		}
		this.step(w, h, f, e, dt);
		if (!this.n) return;
		const a = Math.min(1, Math.max(0, l.intensity));
		const anyText = l.text.length > 0;
		const prevOp = ctx.globalCompositeOperation;
		ctx.globalCompositeOperation = 'lighter';
		const colors = [c.primary, c.secondary, c.spark];
		for (let pass = 0; pass < 2; pass++) {
			ctx.globalAlpha = (pass === 0 ? 0.12 : 0.8) * a;
			for (let k = 0; k < 3; k++) {
				ctx.fillStyle = colors[k];
				ctx.beginPath();
				for (let i = 0; i < this.n; i++) {
					if (this.kind[i] !== k) continue;
					const age = this.max[i] - this.life[i];
					// The envelope (fade in and out) shows as size: one fill per colour, no per-dot alpha.
					let env = Math.min(1, age / 0.4, this.life[i] / (this.max[i] * 0.45));
					const x = this.xs[i];
					const y = this.ys[i];
					const halo = this.size[i] * 3;
					if (anyText) env *= textFade(l.text, x - halo, y - halo, x + halo, y + halo);
					const rad = (pass === 0 ? halo : this.size[i]) * env;
					if (rad < 0.3) continue;
					ctx.moveTo(x + rad, y);
					ctx.arc(x, y, rad, 0, Math.PI * 2);
				}
				ctx.fill();
			}
		}
		ctx.globalCompositeOperation = prevOp;
		ctx.globalAlpha = 1;
	}
}
