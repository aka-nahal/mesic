// Ribbons: three silk ribbons drifting across the middle of the stage. The lows swing the first,
// the mids the second, the highs the third; loudness speeds them up, and the slow, slope-limited
// glow thickens them (an area that size must never pump at the beat). On phones they flow through
// the free strip under the title. Behind lyrics they fade right down, baked into their gradients.
// Port of ribbons_painter.dart.
import type { VisualColors } from '../../palette';
import type { VisualizerEngine } from '../signal';
import { TEXT_FEATHER, floorBand, sameColors, textFade, type Painter, type StageLayout } from './common';

const POINTS = 96;
const RIBBONS = 3;
const STRANDS = 4;
const REACH = 0.31;
const SPEED = [0.15, 0.38, 0.6, 0.22, 0.45, 0.31, 0.27, 0.52, 0.18];
const FREQ = [1.0, 2.3, 3.7, 0.8, 1.9, 3.1, 1.3, 2.7, 4.2];
const ALPHAS = [0.55, 0.45, 0.35];
const THICK = [1.25, 1.0, 0.75];
const OFFSETS = [-0.05, 0.0, 0.06];

/** Mix two `#rrggbb` colours. */
function mixHex(a: string, b: string, t: number): [number, number, number] {
	const pa = [1, 3, 5].map((i) => parseInt(a.slice(i, i + 2), 16));
	const pb = [1, 3, 5].map((i) => parseInt(b.slice(i, i + 2), 16));
	return [0, 1, 2].map((i) => Math.round(pa[i] + (pb[i] - pa[i]) * t)) as [number, number, number];
}

export class RibbonsStyle implements Painter {
	readonly style = 'ribbons' as const;
	readonly settled = true;
	private phase = new Float64Array(RIBBONS * 3);
	private top = new Float32Array(POINTS);
	private bottom = new Float32Array(POINTS);
	private fills: CanvasGradient[] = [];
	private strand: CanvasGradient | null = null;
	private colors: VisualColors | null = null;
	private key = '';
	private lastTime = NaN;
	/** The lane at the last paint (tests). */
	lane: [number, number] = [0, 0];

	/** A horizontal gradient of `stops` dipped behind the text that crosses the lane. */
	private masked(ctx: CanvasRenderingContext2D, w: number, laneTop: number, laneBottom: number, text: StageLayout['text'], colors: { c: string; a: number }[], at: number[]) {
		const pos = new Set(at);
		const f = TEXT_FEATHER;
		for (const t of text) {
			if (t.t >= laneBottom || t.b <= laneTop) continue;
			for (const x of [t.l - f, t.l - (f * 2) / 3, t.l - f / 3, t.l, t.r, t.r + f / 3, t.r + (f * 2) / 3, t.r + f]) if (x > 0 && x < w) pos.add(x / w);
		}
		const sorted = [...pos].sort((a, b) => a - b);
		const g = ctx.createLinearGradient(0, 0, w, 0);
		for (const u of sorted) {
			let i = 1;
			while (i < at.length - 1 && u > at[i]) i++;
			const span = at[i] - at[i - 1];
			const k = span <= 0 ? 1 : Math.min(1, Math.max(0, (u - at[i - 1]) / span));
			const [r, gg, b] = mixHex(colors[i - 1].c, colors[i].c, k);
			const alpha = (colors[i - 1].a + (colors[i].a - colors[i - 1].a) * k) * textFade(text, u * w, laneTop, u * w, laneBottom);
			g.addColorStop(u, `rgba(${r},${gg},${b},${Math.round(alpha * 1000) / 1000})`);
		}
		return g;
	}

	private gradients(ctx: CanvasRenderingContext2D, w: number, c: VisualColors, laneTop: number, laneBottom: number, l: StageLayout) {
		const key = `${w}|${laneTop}|${laneBottom}|${l.text.map((t) => `${t.l},${t.t},${t.r},${t.b}`).join(';')}`;
		if (sameColors(this.colors, c) && key === this.key) return;
		this.colors = c;
		this.key = key;
		const glow = c.glow.slice(0, 7);
		const sets = [
			[c.primary, c.secondary, c.primary],
			[c.secondary, glow, c.secondary],
			[c.spark, c.primary, c.secondary]
		];
		const at = [0, 0.14, 0.5, 0.86, 1];
		this.fills = sets.map((s) =>
			this.masked(ctx, w, laneTop, laneBottom, l.text, [{ c: s[0], a: 0 }, { c: s[0], a: 1 }, { c: s[1], a: 1 }, { c: s[2], a: 1 }, { c: s[2], a: 0 }], at)
		);
		this.strand = this.masked(ctx, w, laneTop, laneBottom, l.text, [{ c: c.spark, a: 0 }, { c: c.spark, a: 1 }, { c: c.spark, a: 0 }], [0, 0.5, 1]);
	}

	paint(ctx: CanvasRenderingContext2D, w: number, h: number, e: VisualizerEngine, c: VisualColors, l: StageLayout) {
		const dt = Number.isNaN(this.lastTime) ? 0 : Math.min(0.1, Math.max(0, e.time - this.lastTime));
		this.lastTime = e.time;
		const f = l.focus;
		const band = f && f.r - f.l > w * 0.6 ? floorBand(l, w, h, 64) : null;
		let laneTop = band?.t ?? h * (0.5 - REACH);
		let laneBottom = band?.b ?? h * (0.5 + REACH);
		// Text just above or below the lane narrows it; text across the middle dims the ribbons.
		const c0 = (laneTop + laneBottom) / 2;
		const keep = (laneBottom - laneTop) * 0.6;
		for (const t of l.text) {
			if (t.t >= laneBottom || t.b <= laneTop) continue;
			if (t.t > c0 && t.t - 8 - laneTop >= keep) laneBottom = t.t - 8;
			if (t.b < c0 && laneBottom - t.b - 8 >= keep) laneTop = t.b + 8;
		}
		this.lane = [laneTop, laneBottom];
		const unit = (laneBottom - laneTop) / (REACH * 2);
		const mid = (laneTop + laneBottom) / 2;
		this.gradients(ctx, w, c, laneTop, laneBottom, l);
		const speedUp = 1 + 0.5 * e.level;
		for (let i = 0; i < this.phase.length; i++) this.phase[i] += SPEED[i] * speedUp * dt;
		const a = Math.min(1, Math.max(0, l.intensity));
		const step = w / (POINTS - 1);
		const spread = band ? 0.4 : 1;
		const body = band ? 1.8 : 1;
		const prevOp = ctx.globalCompositeOperation;
		ctx.globalCompositeOperation = 'lighter';
		for (let k = 0; k < RIBBONS; k++) {
			const drive = k === 0 ? e.bass : k === 1 ? e.mid : e.treble;
			const cy = mid + unit * OFFSETS[k] * spread;
			const amp = unit * (0.035 + 0.15 * drive) * (band ? 0.85 : 1);
			const th = unit * (0.018 + 0.075 * e.glow) * THICK[k] * body;
			const p0 = this.phase[k * 3];
			const p1 = this.phase[k * 3 + 1];
			const p2 = this.phase[k * 3 + 2];
			const f0 = FREQ[k * 3];
			const f1 = FREQ[k * 3 + 1];
			const f2 = FREQ[k * 3 + 2];
			for (let i = 0; i < POINTS; i++) {
				const u = i / (POINTS - 1);
				const x = u * Math.PI * 2;
				const y = cy + amp * (0.6 * Math.sin(x * f0 + p0) + 0.28 * Math.sin(x * f1 + p1) + 0.12 * Math.sin(x * f2 + p2));
				const t = th * (0.25 + 0.75 * Math.sin(Math.PI * u)) * (0.55 + 0.45 * Math.sin(x * 0.9 + p1 * 1.3));
				this.top[i] = y - t / 2;
				this.bottom[i] = y + t / 2;
			}
			ctx.beginPath();
			ctx.moveTo(0, this.top[0]);
			for (let i = 0; i < POINTS - 1; i++) ctx.quadraticCurveTo(i * step, this.top[i], (i + 0.5) * step, (this.top[i] + this.top[i + 1]) / 2);
			ctx.lineTo(w, this.top[POINTS - 1]);
			ctx.lineTo(w, this.bottom[POINTS - 1]);
			for (let i = POINTS - 1; i > 0; i--) ctx.quadraticCurveTo(i * step, this.bottom[i], (i - 0.5) * step, (this.bottom[i] + this.bottom[i - 1]) / 2);
			ctx.lineTo(0, this.bottom[0]);
			ctx.closePath();
			ctx.globalAlpha = ALPHAS[k] * a;
			ctx.fillStyle = this.fills[k];
			ctx.fill();

			// Silk: a few fine strands inside the ribbon.
			ctx.beginPath();
			for (let n = 1; n <= STRANDS; n++) {
				const q = n / (STRANDS + 1);
				ctx.moveTo(0, this.top[0] + (this.bottom[0] - this.top[0]) * q);
				for (let i = 0; i < POINTS - 1; i += 2) {
					const j = Math.min(POINTS - 1, i + 2);
					ctx.quadraticCurveTo((i + 1) * step, this.top[i + 1] + (this.bottom[i + 1] - this.top[i + 1]) * q, j * step, this.top[j] + (this.bottom[j] - this.top[j]) * q);
				}
			}
			ctx.globalAlpha = 0.22 * a;
			ctx.strokeStyle = this.strand!;
			ctx.lineWidth = 0.9;
			ctx.stroke();
		}
		ctx.globalCompositeOperation = prevOp;
		ctx.globalAlpha = 1;
	}
}
