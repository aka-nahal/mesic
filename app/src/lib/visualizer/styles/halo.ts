// Halo: 128 fine rays around the artwork, lows at the bottom and highs at the top on both sides,
// on a slowly turning sweep of the cover's colours, with a soft glow behind. Rays that would cross
// into the top bar or reach lyrics beside the cover ease off before them; above a title under the
// cover the rays fade out one by one and nothing crosses into the title. Port of halo_painter.dart.
import type { VisualColors } from '../../palette';
import { BANDS } from '../spectrum';
import { catmullRom, type VisualizerEngine } from '../signal';
import { haloGlowAlpha, focusIn, rgba, sameColors, topIn, type Painter, type StageLayout } from './common';

const RAYS = 128;
const TAU = Math.PI * 2;

/** `len` eased off so it never passes `room` (a soft knee, no flat top). */
function ease(len: number, room: number): number {
	if (room <= 0) return 0;
	const knee = room * 0.6;
	if (len <= knee) return len;
	const x = (2 * (len - knee)) / (room - knee);
	if (x > 20) return room;
	const t = Math.exp(x);
	return knee + ((room - knee) * (t - 1)) / (t + 1);
}

export class HaloStyle implements Painter {
	readonly style = 'halo' as const;
	readonly settled = true;
	private rays = new Float32Array(RAYS * 4);
	private tipX = new Float32Array(RAYS);
	private tipY = new Float32Array(RAYS);
	private fade = new Float32Array(RAYS);
	private sweep: CanvasGradient | string | null = null;
	private glow: CanvasGradient | null = null;
	private colors: VisualColors | null = null;
	private key = '';
	/** Highest ray tip at the last paint (tests). */
	highest = 0;

	private gradients(ctx: CanvasRenderingContext2D, c: VisualColors, cx: number, cy: number, r0: number) {
		const key = `${cx}|${cy}|${r0}`;
		if (sameColors(this.colors, c) && key === this.key) return;
		this.colors = c;
		this.key = key;
		if (typeof ctx.createConicGradient === 'function') {
			const g = ctx.createConicGradient(0, 0, 0);
			g.addColorStop(0, c.primary);
			g.addColorStop(0.3, c.secondary);
			g.addColorStop(0.5, c.spark);
			g.addColorStop(0.7, c.secondary);
			g.addColorStop(1, c.primary);
			this.sweep = g;
		} else {
			const g = ctx.createLinearGradient(-r0 * 2, 0, r0 * 2, 0);
			g.addColorStop(0, c.primary);
			g.addColorStop(0.5, c.secondary);
			g.addColorStop(1, c.primary);
			this.sweep = g;
		}
		const gl = ctx.createRadialGradient(cx, cy, 0, cx, cy, r0 * 1.6);
		gl.addColorStop(0, rgba(c.glow, 0));
		gl.addColorStop(0.32, rgba(c.glow, 0));
		gl.addColorStop(0.55, rgba(c.glow, 1));
		gl.addColorStop(0.78, rgba(c.glow, 0.35));
		gl.addColorStop(1, rgba(c.glow, 0));
		this.glow = gl;
	}

	paint(ctx: CanvasRenderingContext2D, w: number, h: number, e: VisualizerEngine, colors: VisualColors, l: StageLayout) {
		const f = focusIn(l, w, h);
		const side = Math.min(f.r - f.l, f.b - f.t);
		const cx = (f.l + f.r) / 2;
		const cy = (f.t + f.b) / 2;
		const r0 = 0.62 * side;
		const r = r0 * (1 + 0.02 * e.beat);
		this.gradients(ctx, colors, cx, cy, r0);
		const intensity = l.intensity;

		// Soft glow behind the cover; brightness only through the slow, slope-limited glow.
		ctx.globalAlpha = haloGlowAlpha(e.glow, intensity);
		ctx.fillStyle = this.glow!;
		ctx.beginPath();
		ctx.arc(cx, cy, r0 * 1.6, 0, TAU);
		ctx.fill();

		const rot = e.time * 0.02 * TAU;
		const lenScale = 0.22;
		const base = 6;
		const top = topIn(l) + 4;
		const outer = r * 1.02 + base + lenScale * side;

		// The title right under the cover: rays fade out over a band above it.
		const av = l.avoid;
		const fade = !!av && av.t >= f.b && av.t < cy + outer && av.l < cx + outer && av.r > cx - outer;
		const y1 = fade ? Math.max(f.b + 8, av!.t - 6) : Infinity;
		const y0 = fade ? f.b - (y1 - f.b) * 0.5 : Infinity;

		let highest = Infinity;
		let faded = 0;
		for (let i = 0; i < RAYS; i++) {
			const phi = i / RAYS;
			const d = phi <= 0.5 ? phi * 2 : (1 - phi) * 2; // 0 at the bottom, 1 at the top
			const v = catmullRom(e.bands, d * (BANDS - 1));
			let len = base + v * lenScale * side;
			const down = Math.cos(phi * TAU);
			const across = -Math.sin(phi * TAU);
			const up = -down;
			if (up > 0.05) len = ease(len, (cy - top) / up - r);
			// Lyrics or up next beside the cover: rays ease off before the text.
			for (let k = 0; k < l.text.length; k++) {
				const t = l.text[k];
				if (fade && t.l === av!.l && t.t === av!.t && t.r === av!.r && t.b === av!.b) continue;
				const y = cy + down * r;
				if (y < t.t || y > t.b) continue;
				if (across > 0.05 && t.l >= cx) len = ease(len, (t.l - 12 - cx) / across - r);
				if (across < -0.05 && t.r <= cx) len = ease(len, (cx - t.r - 12) / -across - r);
			}
			highest = Math.min(highest, cy - up * (r + len));
			// Rays stay put on screen; the canvas turns underneath for the gradient.
			const a = Math.PI / 2 + phi * TAU - rot;
			const ca = Math.cos(a);
			const sa = Math.sin(a);
			const j = i * 4;
			this.rays[j] = ca * r;
			this.rays[j + 1] = sa * r;
			this.rays[j + 2] = ca * (r + len);
			this.rays[j + 3] = sa * (r + len);
			this.tipX[i] = ca * (r + len);
			this.tipY[i] = sa * (r + len);
			const low = cy + down * (down > 0 ? r + len : r);
			const kf = low <= y0 ? 1 : low >= y1 ? 0 : 1 - (low - y0) / (y1 - y0);
			this.fade[i] = kf;
			if (kf < 1) faded++;
		}
		this.highest = highest;

		const rayAlpha = Math.min(1, 0.92 * intensity + 0.08);
		ctx.save();
		if (fade) {
			ctx.beginPath();
			ctx.rect(cx - outer - 8, cy - outer - 8, outer * 2 + 16, y1 - (cy - outer - 8));
			ctx.clip();
		}
		ctx.translate(cx, cy);
		ctx.rotate(rot);
		ctx.strokeStyle = this.sweep!;
		ctx.lineCap = 'round';
		ctx.lineWidth = Math.max(1, ((TAU * r) / RAYS) * 0.3);
		ctx.globalAlpha = rayAlpha;
		ctx.beginPath();
		for (let i = 0; i < RAYS; i++) {
			if (this.fade[i] < 1) continue;
			const j = i * 4;
			ctx.moveTo(this.rays[j], this.rays[j + 1]);
			ctx.lineTo(this.rays[j + 2], this.rays[j + 3]);
		}
		ctx.stroke();
		if (faded) {
			for (let i = 0; i < RAYS; i++) {
				const k = this.fade[i];
				if (k >= 1 || k <= 0) continue;
				const j = i * 4;
				ctx.globalAlpha = rayAlpha * k;
				ctx.beginPath();
				ctx.moveTo(this.rays[j], this.rays[j + 1]);
				ctx.lineTo(this.rays[j + 2], this.rays[j + 3]);
				ctx.stroke();
			}
		}
		// A smooth closed line through the tips (midpoint quadratic curves), above the fade band.
		if (fade) {
			ctx.restore();
			ctx.save();
			ctx.beginPath();
			ctx.rect(cx - outer - 8, cy - outer - 8, outer * 2 + 16, y0 - (cy - outer - 8));
			ctx.clip();
			ctx.translate(cx, cy);
			ctx.rotate(rot);
			ctx.strokeStyle = this.sweep!;
		}
		ctx.globalAlpha = 0.5 * intensity;
		ctx.lineWidth = 2;
		ctx.lineJoin = 'round';
		ctx.beginPath();
		const n = RAYS;
		ctx.moveTo((this.tipX[n - 1] + this.tipX[0]) / 2, (this.tipY[n - 1] + this.tipY[0]) / 2);
		for (let i = 0; i < n; i++) {
			const j = (i + 1) % n;
			ctx.quadraticCurveTo(this.tipX[i], this.tipY[i], (this.tipX[i] + this.tipX[j]) / 2, (this.tipY[i] + this.tipY[j]) / 2);
		}
		ctx.closePath();
		ctx.stroke();
		ctx.restore();
		ctx.globalAlpha = 1;
	}
}
