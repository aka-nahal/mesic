// A smooth position for every animation frame. Browsers advance `audio.currentTime` in coarse
// steps (Firefox ~250 ms), so the clock predicts from the last anchor and slews small errors
// away; a jump (seek, track change, a quality switch) snaps. Port of playback_clock.dart.

/** Differences above this snap instead of slewing (seconds). */
export const SNAP_ABOVE = 0.3;
/** Share of a small error corrected per reading. */
export const SLEW = 0.2;

export class PlaybackClock {
	private anchorPos = 0;
	private anchorWall = 0;
	private playing = false;
	private rate = 1;
	private duration = Infinity;
	private started = false;
	/** The last reading (a repeat of it is not news: see update). */
	private lastReading = NaN;
	private readonly wall: () => number;

	/** `wall`: seconds from a monotonic clock (performance.now by default). */
	constructor(wall?: () => number) {
		this.wall = wall ?? (() => performance.now() / 1000);
	}

	/**
	 * A reading from the player: `position` and `duration` in seconds, `rate` the playback rate
	 * (0 or `playing` false while paused or buffering: the clock holds still).
	 */
	update(position: number, o: { playing: boolean; rate?: number; duration?: number }) {
		const wall = this.wall();
		const pos = Number.isFinite(position) ? position : 0;
		const rate = o.rate && o.rate > 0 ? o.rate : 1;
		this.duration = o.duration && o.duration > 0 ? o.duration : Infinity;
		const changed = o.playing !== this.playing || rate !== this.rate;
		const repeat = pos === this.lastReading;
		this.lastReading = pos;
		if (!this.started || changed || !o.playing) {
			this.anchorPos = pos;
			this.anchorWall = wall;
		} else if (repeat) {
			// Called every frame, but coarse clocks repeat a reading for ~250 ms: slewing towards it
			// again each frame would drag the clock back. Only a reading far behind (the element
			// really stopped) pulls it in.
			if (this.at(wall) - pos > SNAP_ABOVE) {
				this.anchorPos = pos;
				this.anchorWall = wall;
			}
		} else {
			const predicted = this.at(wall);
			const err = pos - predicted;
			this.anchorPos = Math.abs(err) > SNAP_ABOVE ? pos : predicted + err * SLEW;
			this.anchorWall = wall;
		}
		this.started = true;
		this.playing = o.playing;
		this.rate = rate;
	}

	/** A new track: hold at 0 until its first reading. */
	reset() {
		this.started = false;
		this.lastReading = NaN;
		this.anchorPos = 0;
		this.anchorWall = this.wall();
		this.playing = false;
	}

	private at(wall: number): number {
		const p = this.playing ? this.anchorPos + (wall - this.anchorWall) * this.rate : this.anchorPos;
		if (p < 0) return 0;
		return p > this.duration ? this.duration : p;
	}

	/** The position now, in seconds. */
	now(): number {
		return this.at(this.wall());
	}
}
