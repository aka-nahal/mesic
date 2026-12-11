import type { Rect } from './geometry';
import type { StageLayout } from './styles/common';

/** Seconds for each half of a layout change: the old layout fades out, then the new one fades in. */
export const LAYOUT_FADE = 1.1;

const sameRect = (a: Rect | null, b: Rect | null) =>
	a === b || (!!a && !!b && Math.abs(a.l - b.l) < 0.5 && Math.abs(a.t - b.t) < 0.5 && Math.abs(a.r - b.r) < 0.5 && Math.abs(a.b - b.b) < 0.5);

export function sameLayout(a: StageLayout, b: StageLayout): boolean {
	return (
		a.intensity === b.intensity &&
		sameRect(a.focus, b.focus) &&
		sameRect(a.avoid, b.avoid) &&
		sameRect(a.bounds, b.bounds) &&
		a.text.length === b.text.length &&
		a.text.every((r, i) => sameRect(r, b.text[i]))
	);
}

/**
 * Moves the visuals from one stage layout to the next without a jump in brightness: the old
 * arrangement dims out, the new one comes up (a new song without lyrics, lyrics focus, up next).
 * Each half is linear and slow enough that the canvas never changes by much within a third of a second.
 */
export class LayoutFade {
	private shown: StageLayout | null = null;
	private pending: StageLayout | null = null;
	/** 0…1 visibility of the shown layout. */
	k = 1;
	private readonly out: StageLayout = { focus: null, avoid: null, bounds: null, text: [], intensity: 1 };

	/** A new layout from the stage. `instant` swaps it in at once (first frame, a resize). */
	set(next: StageLayout, instant = false) {
		if (!this.shown || instant) {
			this.shown = next;
			this.pending = null;
			this.k = 1;
			return;
		}
		if (sameLayout(next, this.pending ?? this.shown)) {
			if (this.pending) this.pending = next;
			else this.shown = next;
			return;
		}
		if (sameLayout(next, this.shown) && this.pending) {
			// Changed back before the swap: fade the same one in again.
			this.shown = next;
			this.pending = null;
			return;
		}
		this.pending = next;
	}

	get busy(): boolean {
		return this.pending !== null || this.k < 1;
	}

	/** Advance by `dt` seconds; returns the layout to paint this frame (shared object). */
	step(dt: number): StageLayout {
		const rate = dt / LAYOUT_FADE;
		if (this.pending) {
			this.k = Math.max(0, this.k - rate);
			if (this.k === 0) {
				this.shown = this.pending;
				this.pending = null;
			}
		} else if (this.k < 1) this.k = Math.min(1, this.k + rate);
		const s = this.shown ?? this.out;
		this.out.focus = s.focus;
		this.out.avoid = s.avoid;
		this.out.bounds = s.bounds;
		this.out.text = s.text;
		this.out.intensity = s.intensity * this.k;
		return this.out;
	}
}
