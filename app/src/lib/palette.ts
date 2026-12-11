// Artwork-driven colour: a small palette extracted from a cover with the same colour science as
// the app (client/lib/core/theme/palette.dart): Celebi quantizer + Score, tones set in HCT so
// text on top always has contrast.
import { Hct, QuantizerCelebi, Score } from '@material/material-color-utilities';
import { webCoverUrl } from './web/api';

export type PaletteMode = 'dark' | 'light';

const PINK = 0xffd42a6c;
const VIOLET = 0xff7b5cff;

/** Colours derived from one artwork. */
export interface ArtworkPalette {
	/** The most "theme-worthy" colour (Score's first pick). */
	seed: Hct;
	/** A second hue for two-tone gradients. */
	secondary: Hct;
	/** The most common colour of the image (ARGB). */
	dominant: number;
	/** No cover or no colour: brand-tinted defaults. */
	fallback: boolean;
}

export const BRAND: ArtworkPalette = { seed: Hct.fromInt(PINK), secondary: Hct.fromInt(VIOLET), dominant: PINK, fallback: true };

/** Palette from quantized colours (colour → pixel count). */
export function fromColors(colorToCount: Map<number, number>): ArtworkPalette {
	if (!colorToCount.size) return BRAND;
	let dominant = 0;
	let best = -1;
	for (const [c, n] of colorToCount) if (n > best) [dominant, best] = [c, n];
	const scored = Score.score(colorToCount, { desired: 3, fallbackColorARGB: PINK });
	const seed = Hct.fromInt(scored[0]);
	const second = scored.length > 1 ? Hct.fromInt(scored[1]) : Hct.fromInt(dominant);
	// Near-greyscale art: keep its mood, add only a hint of colour.
	const grey = Hct.fromInt(dominant).chroma < 8 && seed.chroma < 12;
	return {
		seed: grey ? Hct.from(seed.hue, 6, seed.tone) : seed,
		secondary: Math.abs(second.hue - seed.hue) < 12 ? Hct.from((seed.hue + 40) % 360, second.chroma, second.tone) : second,
		dominant,
		fallback: false
	};
}

/** `#rrggbb` of an ARGB int. */
export const hex = (argb: number) => `#${(argb & 0xffffff).toString(16).padStart(6, '0')}`;

function tone(h: Hct, maxChroma: number, t: number, minChroma?: number): string {
	let c = Math.min(Math.max(h.chroma, 0), maxChroma);
	if (minChroma !== undefined && h.chroma >= 8 && c < minChroma) c = minChroma;
	return hex(Hct.from(h.hue, c, t).toInt());
}

/** Rich backdrop behind the player and collection headers. */
export const backdrop = (p: ArtworkPalette, m: PaletteMode) => (m === 'dark' ? tone(p.seed, 48, 26) : tone(p.seed, 36, 88));
/** Second gradient stop (deeper, other hue). */
export const backdropDeep = (p: ArtworkPalette, m: PaletteMode) => (m === 'dark' ? tone(p.secondary, 40, 12) : tone(p.secondary, 30, 94));
/** Soft glow blobs drifting over the backdrop. */
export const glow = (p: ArtworkPalette, m: PaletteMode) => (m === 'dark' ? tone(p.seed, 70, 46, 36) : tone(p.seed, 60, 76));
/** Buttons and progress drawn on the backdrop; readable against it. */
export const accent = (p: ArtworkPalette, m: PaletteMode) => (m === 'dark' ? tone(p.seed, 90, 78, 40) : tone(p.seed, 80, 38, 40));
export const onAccent = (p: ArtworkPalette, m: PaletteMode) => (m === 'dark' ? tone(p.seed, 24, 10) : '#ffffff');

export interface VisualColors {
	primary: string;
	secondary: string;
	/** Translucent (alpha .6). */
	glow: string;
	spark: string;
}

/** Colours for the visualizer on the always-dark stage (chroma capped at 70). */
export function visualColors(p: ArtworkPalette): VisualColors {
	const g = tone(p.seed, 70, 55, 36);
	return { primary: tone(p.seed, 70, 72, 48), secondary: tone(p.secondary, 70, 62, 40), glow: `${g}99`, spark: tone(p.seed, 16, 90) };
}

/** The `--pal-*` custom properties of a palette, as an inline style string. */
export function paletteVars(p: ArtworkPalette, m: PaletteMode): string {
	return `--pal-backdrop: ${backdrop(p, m)}; --pal-deep: ${backdropDeep(p, m)}; --pal-glow: ${glow(p, m)}; --pal-accent: ${accent(p, m)}; --pal-on-accent: ${onAccent(p, m)}`;
}

/** The same properties as a map (to set on an element's style). */
export function paletteEntries(p: ArtworkPalette, m: PaletteMode): [string, string][] {
	return [
		['--pal-backdrop', backdrop(p, m)],
		['--pal-deep', backdropDeep(p, m)],
		['--pal-glow', glow(p, m)],
		['--pal-accent', accent(p, m)],
		['--pal-on-accent', onAccent(p, m)]
	];
}

/** ARGB pixels (alpha ≥ 200) of RGBA bytes. */
export function opaquePixels(rgba: Uint8ClampedArray): number[] {
	const out: number[] = [];
	for (let i = 0; i + 3 < rgba.length; i += 4) {
		if (rgba[i + 3] < 200) continue;
		out.push(((0xff << 24) | (rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2]) >>> 0);
	}
	return out;
}

/** Palette of RGBA bytes (a drawn cover). */
export const paletteOfPixels = (rgba: Uint8ClampedArray) => fromColors(QuantizerCelebi.quantize(opaquePixels(rgba), 24));

// ---------- extraction (browser) ----------
const MAX = 200;
const cache = new Map<string, ArtworkPalette>();
const inflight = new Map<string, Promise<ArtworkPalette>>();

export const cachedPalette = (coverId: string | null | undefined) => (coverId ? cache.get(coverId) : BRAND);

/** Palette of a cover (brand for none or on any error). Cached; covers never change. */
export function extractPalette(coverId: string | null | undefined): Promise<ArtworkPalette> {
	if (!coverId) return Promise.resolve(BRAND);
	const hit = cache.get(coverId);
	if (hit) return Promise.resolve(hit);
	let p = inflight.get(coverId);
	if (!p) {
		p = measure(coverId)
			.then((pal) => {
				cache.set(coverId, pal);
				if (cache.size > MAX) cache.delete(cache.keys().next().value!);
				return pal;
			})
			.catch(() => BRAND)
			.finally(() => inflight.delete(coverId));
		inflight.set(coverId, p);
	}
	return p;
}

let ctx: CanvasRenderingContext2D | null = null;
async function measure(coverId: string): Promise<ArtworkPalette> {
	const img = new Image();
	img.decoding = 'async';
	img.src = webCoverUrl(coverId, 64);
	await img.decode();
	if (!ctx) {
		const c = document.createElement('canvas');
		c.width = c.height = 40;
		ctx = c.getContext('2d', { willReadFrequently: true });
	}
	if (!ctx) return BRAND;
	ctx.clearRect(0, 0, 40, 40);
	ctx.drawImage(img, 0, 0, 40, 40);
	return paletteOfPixels(ctx.getImageData(0, 0, 40, 40).data);
}
