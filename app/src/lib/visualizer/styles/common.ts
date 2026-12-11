// Shared by the visualizer styles: layout types, text fading, colour helpers.
import type { VisualColors } from '../../palette';
import type { Rect } from '../geometry';
import type { VisualizerEngine } from '../signal';
import type { VisualizerStyle } from '../settings.svelte';

export const TEXT_DIM = 0.14;
export const TEXT_FEATHER = 56;

export interface StageLayout {
	/** The artwork (Halo rings it, Bars split around it, Embers rise around it); null: the centre. */
	focus: Rect | null;
	/** The title right under the artwork (rays fade out above it). */
	avoid: Rect | null;
	/** Where visuals may reach (below the top bar, above the dock); null: everywhere. */
	bounds: Rect | null;
	/** Text the visuals keep out of or fade behind. */
	text: Rect[];
	/** Overall strength 0..1. */
	intensity: number;
}

export const emptyLayout = (): StageLayout => ({ focus: null, avoid: null, bounds: null, text: [], intensity: 1 });

export interface Painter {
	readonly style: VisualizerStyle;
	/** Draw one frame (the canvas is already cleared and scaled to CSS px). */
	paint(ctx: CanvasRenderingContext2D, w: number, h: number, e: VisualizerEngine, c: VisualColors, l: StageLayout): void;
	/** Motion the style keeps itself (falling caps) has come to rest. */
	readonly settled: boolean;
}


/** `rgba()` of a `#rrggbb` (or `#rrggbbaa`) colour at `alpha` (times its own alpha). */
export function rgba(hex: string, alpha = 1): string {
	const h = hex.replace('#', '');
	const r = parseInt(h.slice(0, 2), 16);
	const g = parseInt(h.slice(2, 4), 16);
	const b = parseInt(h.slice(4, 6), 16);
	const a0 = h.length >= 8 ? parseInt(h.slice(6, 8), 16) / 255 : 1;
	const a = Math.max(0, Math.min(1, alpha * a0));
	return `rgba(${r},${g},${b},${Math.round(a * 1000) / 1000})`;
}

/**
 * How much of a shape spanning l..r × top..bottom may show: 1 clear of the text, TEXT_DIM behind
 * it, eased over TEXT_FEATHER px beside it (vertical overlap only).
 */
export function textFade(text: Rect[], l: number, top: number, r: number, bottom: number): number {
	let k = 1;
	for (let i = 0; i < text.length; i++) {
		const t = text[i];
		if (t.t >= bottom || t.b <= top) continue;
		const gap = l >= t.r ? l - t.r : r <= t.l ? t.l - r : 0;
		if (gap >= TEXT_FEATHER) continue;
		const x = gap / TEXT_FEATHER;
		const f = TEXT_DIM + (1 - TEXT_DIM) * x * x * (3 - 2 * x);
		if (f < k) k = f;
	}
	return k;
}

/** The artwork's rect, or a square in the middle. */
export function focusIn(l: StageLayout, w: number, h: number): Rect {
	if (l.focus) return l.focus;
	const s = Math.min(w, h) * 0.5;
	return { l: (w - s) / 2, t: (h - s) / 2, r: (w + s) / 2, b: (h + s) / 2 };
}

/** The top edge the visuals keep below. */
export const topIn = (l: StageLayout) => Math.max(0, l.bounds?.t ?? 0);

/**
 * A full-width strip under the artwork and all the text, above the dock, at least `min` tall;
 * null when there isn't one. Phones use it when the artwork fills the width.
 */
export function floorBand(l: StageLayout, w: number, h: number, min = 56): Rect | null {
	const b = l.bounds;
	if (!b || b.b >= h) return null;
	let top = l.focus?.b ?? 0;
	for (const t of l.text) top = Math.max(top, t.b);
	top += 12;
	const bottom = b.b - 8;
	if (bottom - top < min) return null;
	return { l: 0, t: top, r: w, b: bottom };
}

/** Same colours (gradients are rebuilt when they change). */
export const sameColors = (a: VisualColors | null, b: VisualColors) => !!a && a.primary === b.primary && a.secondary === b.secondary && a.glow === b.glow && a.spark === b.spark;

/** A rounded bar path segment (roundRect where the browser has it). */
export function addRoundRect(ctx: CanvasRenderingContext2D, x: number, y: number, w: number, h: number, r: number) {
	if (typeof ctx.roundRect === 'function') ctx.roundRect(x, y, w, h, Math.min(r, w / 2, h / 2));
	else ctx.rect(x, y, w, h);
}

/** Opacity the Halo's large glow takes at engine glow `g` (the only full-stage brightness input). */
export const haloGlowAlpha = (g: number, intensity = 1) => Math.max(0, Math.min(1, (0.3 + 0.12 * g) * intensity));
