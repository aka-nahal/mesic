// Bars: 48 capsules across the stage on a log axis (lows left), with falling peak caps that catch
// the beat and a faint reflection under the baseline. Where they would stand behind the artwork
// they split around it; when the artwork fills the width (phones) they stand in the free strip
// between the title and the controls. Behind lyrics they fade right down. Port of bars_painter.dart.
//
// Photosensitivity: the bands give the shape, but the bars' total area follows the engine's
// slope-limited glow, so a large bright area never pumps at the beat.
import type { VisualColors } from '../../palette';
import { BANDS } from '../spectrum';
import { catmullRom, type VisualizerEngine } from '../signal';
import { addRoundRect, floorBand, focusIn, rgba, sameColors, textFade, topIn, type Painter, type StageLayout } from './common';

export const BAR_COUNT = 48;
const GAP_AROUND = 20;
const BASELINE_AT = 0.78;
const REACH = 0.34;

export class BarsStyle implements Painter {
	readonly style = 'bars' as const;
	settled = true;
	private peak = new Float32Array(BAR_COUNT);
	private hold = new Float32Array(BAR_COUNT);
	private vel = new Float32Array(BAR_COUNT);
	private x = new Float32Array(BAR_COUNT);
	private v = new Float32Array(BAR_COUNT);
	private fade = new Float32Array(BAR_COUNT);
	private barFill: CanvasGradient | null = null;
	private reflFill: CanvasGradient | null = null;
	private colors: VisualColors | null = null;
	private key = '';
	private lastClock = NaN;
	/** Baseline and the highest a bar can reach at the last paint (tests). */
	span: [number, number] = [0, 0];

	private gradients(ctx: CanvasRenderingContext2D, c: VisualColors, baseline: number, maxH: number) {
		const key = `${baseline}|${maxH}`;
		if (sameColors(this.colors, c) && key === this.key) return;
		this.colors = c;
		this.key = key;
		const g = ctx.createLinearGradient(0, baseline - maxH, 0, baseline);
		g.addColorStop(0, c.spark);
		g.addColorStop(0.35, c.primary);
		g.addColorStop(1, c.secondary);
		this.barFill = g;
		const r = ctx.createLinearGradient(0, baseline, 0, baseline + maxH * 0.4);
		r.addColorStop(0, rgba(c.secondary, 0.18));
		r.addColorStop(1, rgba(c.secondary, 0));
		this.reflFill = r;
	}

	paint(ctx: CanvasRenderingContext2D, w: number, h: number, e: VisualizerEngine, c: VisualColors, l: StageLayout) {
		const dt = Number.isNaN(this.lastClock) ? 0 : Math.min(0.1, Math.max(0, e.clock - this.lastClock));
		this.lastClock = e.clock;
		const f = focusIn(l, w, h);
		const av = l.avoid;
		const fw = f.r - f.l;
		// A small artwork (lyrics focus) sits at the top: the bars keep to the bottom.
		const small = Math.min(fw, f.b - f.t) < Math.min(w, h) * 0.25;
		let onCover = !small && !!av && av.t >= f.b && av.t < h * BASELINE_AT;
		let baseline = onCover ? Math.max(f.b, av!.t - 10) : h * BASELINE_AT;
		let maxH = Math.max(h * 0.08, Math.min(h * REACH, baseline - topIn(l) - 12));

		const margin = Math.max(16, w * 0.04);
		const blocked = !small && f.t < baseline && f.b > baseline - maxH;
		const aL = margin;
		let aR = w - margin;
		let bL = w - margin;
		const bR = w - margin;
		if (blocked) {
			aR = Math.min(aR, f.l - GAP_AROUND);
			bL = Math.max(margin, f.r + GAP_AROUND);
		}
		let wa = Math.max(0, aR - aL);
		let wb = Math.max(0, bR - bL);
		const minSide = ((wa + wb) / BAR_COUNT) * 4;
		if (wa < minSide) wa = 0;
		if (wb < minSide) wb = 0;
		if (wa + wb <= 0) {
			wa = w - margin * 2;
			const band = floorBand(l, w, h);
			if (band) {
				onCover = true;
				baseline = band.b;
				maxH = Math.min(band.b - band.t, h * REACH);
			}
		}
		this.gradients(ctx, c, baseline, maxH);
		this.span = [baseline, baseline - maxH];
		const na = wb === 0 ? BAR_COUNT : wa === 0 ? 0 : Math.min(BAR_COUNT - 1, Math.max(1, Math.round((BAR_COUNT * wa) / (wa + wb))));
		const slotA = na === 0 ? Infinity : wa / na;
		const slotB = na === BAR_COUNT ? Infinity : wb / (BAR_COUNT - na);
		const slot = Math.min(slotA, slotB);
		const bw = slot * (1 - 0.22);
		const reflect = onCover ? 0 : maxH * 0.4 + 6;
		for (let j = 0; j < BAR_COUNT; j++) {
			const x = j < na ? aL + j * slotA + (slotA - bw) / 2 : bL + (j - na) * slotB + (slotB - bw) / 2;
			this.x[j] = x;
			this.fade[j] = textFade(l.text, x, baseline - maxH - 10, x + bw, baseline + reflect);
		}

		// The shape from the fast bands; the total from the slow glow.
		let sum = 0;
		for (let j = 0; j < BAR_COUNT; j++) {
			const v = catmullRom(e.bands, (j / (BAR_COUNT - 1)) * (BANDS - 1));
			this.v[j] = v;
			sum += v;
		}
		const mean = sum / BAR_COUNT;
		const cap = 0.12 + 0.6 * e.glow;
		const k = mean > cap ? cap / mean : 1;
		const a = Math.min(1, Math.max(0, l.intensity));
		const gravity = (1.8 * h) / maxH;
		const glow = e.beat > 0.05;
		let settled = true;

		// Caps physics first.
		for (let j = 0; j < BAR_COUNT; j++) {
			const v = this.v[j] * k;
			this.v[j] = v;
			if (v >= this.peak[j]) {
				this.peak[j] = v;
				this.hold[j] = 0.3;
				this.vel[j] = 0;
			} else if (this.hold[j] > 0) this.hold[j] -= dt;
			else {
				this.vel[j] += gravity * dt;
				this.peak[j] = Math.max(v, this.peak[j] - this.vel[j] * dt);
			}
			if (this.peak[j] > v + 1e-4) settled = false;
		}
		this.settled = settled;

		// Bars clear of the text in one fill; the faded ones one by one.
		ctx.fillStyle = this.barFill!;
		ctx.globalAlpha = 0.86 * a;
		ctx.beginPath();
		for (let j = 0; j < BAR_COUNT; j++) {
			if (this.fade[j] < 0.999) continue;
			const bh = Math.max(bw, this.v[j] * maxH);
			addRoundRect(ctx, this.x[j], baseline - bh, bw, bh, bw / 2);
		}
		ctx.fill();
		for (let j = 0; j < BAR_COUNT; j++) {
			if (this.fade[j] >= 0.999) continue;
			const bh = Math.max(bw, this.v[j] * maxH);
			ctx.globalAlpha = 0.86 * a * this.fade[j];
			ctx.beginPath();
			addRoundRect(ctx, this.x[j], baseline - bh, bw, bh, bw / 2);
			ctx.fill();
		}
		if (!onCover) {
			ctx.fillStyle = this.reflFill!;
			ctx.globalAlpha = a;
			ctx.beginPath();
			for (let j = 0; j < BAR_COUNT; j++) {
				if (this.fade[j] < 0.999) continue;
				const bh = Math.max(bw, this.v[j] * maxH);
				addRoundRect(ctx, this.x[j], baseline + 6, bw, bh * 0.4, bw / 2);
			}
			ctx.fill();
		}
		// Peak caps; on a beat they glow (a wider, fainter cap under each, no blur filter).
		ctx.fillStyle = c.spark;
		if (glow) {
			ctx.globalAlpha = 0.28 * e.beat * a;
			ctx.beginPath();
			for (let j = 0; j < BAR_COUNT; j++) {
				if (this.fade[j] < 0.999) continue;
				const capY = baseline - Math.max(bw, this.peak[j] * maxH) - 7;
				addRoundRect(ctx, this.x[j] - 2.5, capY - 2.5, bw + 5, 8, 4);
			}
			ctx.fill();
		}
		const capA = (0.55 + 0.45 * e.beat) * a;
		ctx.globalAlpha = capA;
		ctx.beginPath();
		for (let j = 0; j < BAR_COUNT; j++) {
			if (this.fade[j] < 0.999) continue;
			const capY = baseline - Math.max(bw, this.peak[j] * maxH) - 7;
			addRoundRect(ctx, this.x[j], capY, bw, 3, 1.5);
		}
		ctx.fill();
		for (let j = 0; j < BAR_COUNT; j++) {
			if (this.fade[j] >= 0.999) continue;
			const capY = baseline - Math.max(bw, this.peak[j] * maxH) - 7;
			ctx.globalAlpha = capA * this.fade[j];
			ctx.beginPath();
			addRoundRect(ctx, this.x[j], capY, bw, 3, 1.5);
			ctx.fill();
		}
		ctx.globalAlpha = 1;
	}
}
