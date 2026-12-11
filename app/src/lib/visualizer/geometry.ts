// Where everything sits on the full-screen stage, for every window shape. Pure: the visualizer
// (the Halo ring, Bars around the cover) and the content read the same rects, no measuring.
// Port of stage_geometry.dart, same modes and numbers.

export type StageMode = 'phonePortrait' | 'phoneLandscape' | 'compact' | 'cinema' | 'ultrawide';

/** A rectangle by its edges (CSS px). */
export interface Rect {
	l: number;
	t: number;
	r: number;
	b: number;
}
export const rect = (l: number, t: number, r: number, b: number): Rect => ({ l, t, r, b });
export const ltwh = (l: number, t: number, w: number, h: number): Rect => ({ l, t, r: l + w, b: t + h });
export const width = (x: Rect) => x.r - x.l;
export const height = (x: Rect) => x.b - x.t;
export const centerX = (x: Rect) => (x.l + x.r) / 2;
export const centerY = (x: Rect) => (x.t + x.b) / 2;
/** `left/top/width/height` style for an absolutely placed element. */
export const place = (x: Rect) => `left:${x.l}px;top:${x.t}px;width:${width(x)}px;height:${height(x)}px`;

export interface Insets {
	top: number;
	right: number;
	bottom: number;
	left: number;
}
export const NO_INSETS: Insets = { top: 0, right: 0, bottom: 0, left: 0 };

export interface StageGeometry {
	mode: StageMode;
	w: number;
	h: number;
	/** The artwork (a square). */
	art: Rect;
	/** Title, artist and album. */
	meta: Rect;
	/** Lyrics or up next (lyrics focus: the lyrics). */
	side?: Rect;
	/** Ultrawide's third column (up next). */
	side2?: Rect;
	/** Progress and transport. */
	dock: Rect;
	/** "Playing from" and the stage buttons (none in phone landscape). */
	topBar?: Rect;
	titleSize: number;
	artistSize: number;
	lyricSize: number;
	/** The meta text is centred under the art (no side panel). */
	centered: boolean;
	/** Lyrics (or up next) focus: small art, big panel. */
	focus: boolean;
	phone: boolean;
	/** The dock stacks its controls in rows (phones, and windows too narrow for one row). */
	phoneDock: boolean;
}

export const TOP_BAR = 56;
/** Narrower than this, the dock uses the stacked phone layout. */
export const DESKTOP_DOCK_MIN = 600;
/** Room kept above the artwork for the Halo ring, as a part of the artwork's side. */
export const RING_ROOM = 0.1;

const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));

export function modeFor(w: number, h: number): StageMode {
	if (w < 600 && h >= w) return 'phonePortrait';
	if (h < 500 && w > h) return 'phoneLandscape';
	if (w < 900 || h < 600) return 'compact';
	if (w / h >= 2) return 'ultrawide';
	return 'cinema';
}

export interface StageOptions {
	/** Small art, big lyrics (or, on phones, up next). */
	lyricsFocus: boolean;
	/** There is a side panel to show (lyrics, or up next is on). */
	hasSide: boolean;
	/** Ultrawide shows lyrics and up next side by side. */
	twoPanels?: boolean;
	/** Text zoom, so the title block is tall enough for its text. */
	textScale?: number;
}

export function computeStage(w: number, h: number, safe: Insets, o: StageOptions): StageGeometry {
	const mode = modeFor(w, h);
	const textScale = o.textScale ?? 1;
	const short = Math.min(w, h);
	const pad = clamp(short * 0.05, 16, 64);
	const title = clamp(w * 0.028, 28, 64);
	const artist = Math.max(18, title * 0.5);
	const lyric = clamp(w * 0.022, 22, 44);
	const left = safe.left + pad;
	const right = w - safe.right - pad;
	const top = safe.top;
	const bottom = h - safe.bottom;
	const base = { mode, w, h, centered: false, focus: false, phone: mode === 'phonePortrait' || mode === 'phoneLandscape' };
	const done = (g: Omit<StageGeometry, 'phoneDock' | 'mode' | 'w' | 'h' | 'phone' | 'centered' | 'focus'> & { centered?: boolean; focus?: boolean }): StageGeometry => {
		const out = { ...base, ...g } as StageGeometry;
		out.phoneDock = out.phone || width(out.dock) < DESKTOP_DOCK_MIN;
		return out;
	};

	if (mode === 'phoneLandscape') {
		const side = Math.max(80, h - 2 * pad - (safe.top + safe.bottom));
		const art = ltwh(left, top + pad, side, side);
		const colL = art.r + pad * 1.2;
		const dockH = 120;
		const dock = rect(colL, bottom - pad - dockH, right, bottom - pad);
		const t = Math.min(title, 30);
		const a = Math.min(artist, 17);
		if (o.lyricsFocus) {
			const meta = rect(colL, top + pad, right - 48, top + pad + t * 1.2 + a * 1.4);
			const strip = rect(colL, meta.b + 8, right, dock.t - 8);
			return done({ art, meta, side: strip, dock, titleSize: t * 0.75, artistSize: a * 0.85, lyricSize: Math.min(lyric, 22), focus: true });
		}
		const meta = rect(colL, top + pad, right - 48, dock.t - 8);
		return done({ art, meta, dock, titleSize: t, artistSize: a, lyricSize: Math.min(lyric, 22) });
	}

	const phone = mode === 'phonePortrait';
	const topBar = rect(left, top, right, top + TOP_BAR);
	const dockH = phone || right - left < DESKTOP_DOCK_MIN ? 176 : 112;
	const dockBottom = bottom - Math.max(8, pad * 0.4);
	const dock = rect(left, dockBottom - dockH, right, dockBottom);
	const content = rect(left, topBar.b + 8, right, dock.t - 16);
	const metaH = (title * 1.12 * 2 + artist * 1.5) * textScale + 6;

	if (phone) {
		const t = Math.min(title, 32);
		const a = Math.min(artist, 18);
		const phoneMetaH = (t * 1.08 * 2 + a * 1.5) * textScale + 8;
		if (o.lyricsFocus) {
			const art = ltwh(left, content.t + 4, 56, 56);
			const meta = rect(art.r + 12, art.t, right, art.t + Math.max(56, 44 * textScale + 4));
			return done({
				art,
				meta,
				side: rect(left - pad + 8, meta.b + 16, right + pad - 8, content.b),
				dock,
				topBar,
				titleSize: 20,
				artistSize: 15,
				lyricSize: lyric,
				focus: true
			});
		}
		const side = Math.max(80, Math.min(Math.min(w - 48, h * 0.48), height(content) - phoneMetaH - 24));
		const art = ltwh((w - side) / 2, content.t + Math.max(4, (height(content) - side - phoneMetaH - 24) * 0.35), side, side);
		const meta = rect(art.l, art.b + 24, art.r, art.b + 24 + phoneMetaH);
		return done({ art, meta, dock, topBar, titleSize: t, artistSize: a, lyricSize: lyric });
	}

	// Lyrics focus on larger stages: a small artwork top-left, the lyrics in the middle.
	if (o.lyricsFocus) {
		const maxW = mode === 'ultrawide' ? Math.min(right - left, 2400) : right - left;
		const x0 = (w - maxW) / 2;
		const compact = mode === 'compact';
		const artSide = compact ? 72 : 120;
		const art = ltwh(Math.max(left, x0), content.t + 8, artSide, artSide);
		const t = compact ? 22 : clamp(title * 0.6, 22, 36);
		const a = compact ? 16 : Math.max(16, t * 0.55);
		if (compact) {
			const meta = rect(art.r + 16, art.t, right, art.b);
			return done({ art, meta, side: rect(left, art.b + 16, right, content.b), dock, topBar, titleSize: t, artistSize: a, lyricSize: lyric, focus: true });
		}
		const lyricsL = x0 + maxW * 0.2;
		const meta = rect(art.l, art.b + 16, Math.max(art.r, lyricsL - pad), art.b + 16 + t * 1.15 * 3 + a * 1.5 * 2);
		return done({
			art,
			meta,
			side: rect(lyricsL, content.t, x0 + maxW * 0.8, content.b),
			dock,
			topBar,
			titleSize: t,
			artistSize: a,
			lyricSize: lyric * 1.15,
			focus: true
		});
	}

	// The artwork with the meta under it, as one block centred vertically in `col`.
	const block = (col: Rect, cap: number, centered: boolean, side?: Rect, side2?: Rect) => {
		const s = Math.max(80, Math.min(cap, (height(content) - 24 - metaH) / (1 + RING_ROOM)));
		const blockH = s * (1 + RING_ROOM) + 24 + metaH;
		const y = content.t + s * RING_ROOM + Math.max(0, (height(content) - blockH) / 2);
		const art = ltwh(centerX(col) - s / 2, y, s, s);
		const metaW = centered ? Math.min(width(col), Math.max(s * 1.4, 520)) : Math.min(width(col), Math.max(s, 360));
		const metaL = centered ? centerX(col) - metaW / 2 : art.l;
		const meta = ltwh(metaL, art.b + 24, Math.min(metaW, col.r - metaL), metaH);
		return done({ art, meta, side, side2, dock, topBar, titleSize: title, artistSize: artist, lyricSize: lyric, centered });
	};

	if (mode === 'compact') {
		const col = rect(Math.max(left, w / 2 - 360), content.t, Math.min(right, w / 2 + 360), content.b);
		return block(col, Math.min(Math.min(width(col) * 0.7, height(content) - 140), 480), true);
	}
	if (mode === 'ultrawide') {
		const maxW = Math.min(right - left, 2400);
		const x0 = (w - maxW) / 2;
		if (o.hasSide && o.twoPanels) {
			const c1 = rect(x0, content.t, x0 + maxW * 0.3, content.b);
			const c2 = rect(c1.r + pad * 0.5, content.t, x0 + maxW * 0.7, content.b);
			const c3 = rect(c2.r + pad * 0.5, content.t, x0 + maxW, content.b);
			return block(c1, Math.min(Math.min(width(c1) * 0.85, height(content) - 150), 720), false, c2, c3);
		}
		if (o.hasSide) {
			const c1 = rect(x0, content.t, x0 + maxW * 0.5, content.b);
			const c2 = rect(c1.r + pad, content.t, x0 + maxW * 0.92, content.b);
			return block(c1, Math.min(Math.min(width(c1) * 0.8, height(content) - 150), 720), false, c2);
		}
		const col = rect(x0, content.t, x0 + maxW, content.b);
		return block(col, Math.min(height(content) - 150, 720), true);
	}
	const half = (right - left) / 2;
	if (o.hasSide) {
		const c1 = rect(left, content.t, left + half, content.b);
		const c2 = rect(left + half + pad * 0.5, content.t + 8, right, content.b);
		return block(c1, Math.min(Math.min(height(content) - 150, half * 0.8), 720), false, c2);
	}
	const col = rect(left, content.t, right, content.b);
	return block(col, Math.min(Math.min(height(content) - 150, half * 0.8), 720), true);
}

/** Two rects share area. */
export const overlaps = (a: Rect, b: Rect) => a.l < b.r && b.l < a.r && a.t < b.b && b.t < a.b;
