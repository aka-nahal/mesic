<script lang="ts" module>
	import type { VisualColors } from '$lib/palette';

	/** Mix two colour sets (`#rrggbb`, glow `#rrggbbaa`) for the 900 ms palette cross-fade. */
	export function mixColors(a: VisualColors, b: VisualColors, t: number): VisualColors {
		const m = (x: string, y: string) => {
			let out = '#';
			const n = Math.min(x.length, y.length);
			for (let i = 1; i + 1 < n; i += 2) {
				const p = parseInt(x.slice(i, i + 2), 16);
				const q = parseInt(y.slice(i, i + 2), 16);
				out += Math.round(p + (q - p) * t).toString(16).padStart(2, '0');
			}
			return out;
		};
		return { primary: m(a.primary, b.primary), secondary: m(a.secondary, b.secondary), glow: m(a.glow, b.glow), spark: m(a.spark, b.spark) };
	}
</script>

<script lang="ts">
	// The stage's visualizer: one canvas, full bleed. It samples the song's spectrum at the audio
	// element's real position (a smoothed clock), runs a frame loop only while there is something
	// to draw (on, visible, not settled after a pause), and draws one still frame otherwise.
	import { onDestroy, onMount } from 'svelte';
	import { playback } from '$lib/playback.svelte';
	import { PlaybackClock } from '$lib/visualizer/clock';
	import { VisualizerEngine } from '$lib/visualizer/signal';
	import { LayoutFade } from '$lib/visualizer/layoutFade';
	import { abortSpectraExcept, cachedSpectrum, loadSpectrum } from '$lib/visualizer/spectrum';
	import { createPainter, type Painter, type StageLayout } from '$lib/visualizer/styles';
	import type { VisualizerStyle } from '$lib/visualizer/settings.svelte';

	let {
		style,
		on = true,
		calm = false,
		colors,
		layout,
		missing = $bindable(false),
		onframe
	}: {
		style: VisualizerStyle;
		/** Draw at all (the engine keeps running for the artwork pulse when `onframe` is set). */
		on?: boolean;
		calm?: boolean;
		colors: VisualColors;
		layout: StageLayout;
		/** The song has no analysis yet: the ambient look plays. */
		missing?: boolean;
		/** Called after each tick (the stage pulses the artwork with the lows). */
		onframe?: (e: VisualizerEngine) => void;
	} = $props();

	const engine = new VisualizerEngine();
	const clock = new PlaybackClock();
	let canvas = $state<HTMLCanvasElement>();
	let ctx: CanvasRenderingContext2D | null = null;
	let painter: Painter | null = null;
	let cssW = 0;
	let cssH = 0;
	let raf = 0;
	/** Gone: nothing may start the frame loop again (late promise callbacks, effects). */
	let destroyed = false;
	let last = 0;
	let visible = typeof document === 'undefined' || document.visibilityState === 'visible';
	const lowPower = typeof navigator !== 'undefined' && (navigator.hardwareConcurrency ?? 8) <= 4;

	// ---------- colours: cross-fade over 900 ms ----------
	let from: VisualColors | null = null;
	let to: VisualColors | null = null;
	let fadeStart = 0;
	function colorsNow(now: number): VisualColors {
		if (!to) return colors;
		if (!from) return to;
		const t = Math.min(1, (now - fadeStart) / 900);
		if (t >= 1) {
			from = null;
			return to;
		}
		const k = t * t * (3 - 2 * t);
		return mixColors(from, to, k);
	}
	let shown: VisualColors | null = null;
	$effect(() => {
		const c = colors;
		if (shown && (shown.primary !== c.primary || shown.secondary !== c.secondary)) {
			from = colorsNow(performance.now());
			fadeStart = performance.now();
			kick();
		}
		to = c;
		shown = c;
	});

	// ---------- the song and its spectrum ----------
	$effect(() => {
		const t = playback.current;
		const id = t?.id ?? null;
		if (id === engine.trackId) return;
		clock.reset();
		engine.setTrack(id, id === null ? null : cachedSpectrum(id));
		missing = false;
		const next = playback.q.items[playback.q.index + 1]?.track.id ?? null;
		abortSpectraExcept([id, next]);
		if (id !== null && !cachedSpectrum(id)) {
			loadSpectrum(id).then((s) => {
				// The stage may have closed while the spectrum was on its way (it can take a while).
				if (destroyed) return;
				engine.setData(id, s);
				if (engine.trackId === id) missing = engine.missing;
				kick();
				// While this song is live, fetch the next one's ahead.
				const n = playback.q.items[playback.q.index + 1]?.track.id;
				if (s && n) void loadSpectrum(n);
			});
		} else if (id !== null && next) void loadSpectrum(next);
		kick();
	});

	$effect(() => {
		engine.calm = calm;
	});
	// The frame loop reads plain copies: a frame can run while the stage fades out, when the
	// parent's values may no longer be read.
	let drawOn = false;
	let frameCb: typeof onframe;
	$effect(() => {
		drawOn = on;
		frameCb = onframe;
	});
	let styleNow: VisualizerStyle | null = null;
	$effect(() => {
		styleNow = style;
		if (styleNow) painter = createPainter(styleNow, { lowPower });
		kick();
	});
	// ---------- layout: a new arrangement dims the old one out first (a window resize swaps at once) ----------
	const fade = new LayoutFade();
	let lastBounds = '';
	$effect(() => {
		const b = layout.bounds;
		const key = b ? `${Math.round(b.r - b.l)}x${Math.round(b.b - b.t)}` : '';
		fade.set(layout, key !== lastBounds);
		lastBounds = key;
		kick();
	});
	$effect(() => {
		// Play, pause, a seek: (re)start the loop or draw a still frame.
		void playback.playing;
		void playback.positionMs;
		void on;
		kick();
	});

	function size() {
		if (!canvas) return;
		const r = canvas.getBoundingClientRect();
		cssW = r.width;
		cssH = r.height;
		const dpr = Math.min(window.devicePixelRatio || 1, 2);
		const scale = cssW * cssH * dpr * dpr > 4_000_000 ? 1 : dpr;
		canvas.width = Math.max(1, Math.round(cssW * scale));
		canvas.height = Math.max(1, Math.round(cssH * scale));
		ctx = canvas.getContext('2d', { alpha: true, desynchronized: true });
		ctx?.setTransform(scale, 0, 0, scale, 0, 0);
		// A new backing store wipes the gradients' cache keys too.
		if (styleNow) painter = createPainter(styleNow, { lowPower });
		kick();
	}

	function frame(now: number) {
		raf = 0;
		const dt = last ? (now - last) / 1000 : 0;
		last = now;
		const t = playback.current;
		const playing = playback.playing && !playback.buffering;
		clock.update(playback.clockMs() / 1000, { playing, rate: playback.rateNow() || 1, duration: t ? t.duration_ms / 1000 : undefined });
		engine.tick(dt, clock.now(), playing);
		frameCb?.(engine);
		const c = colorsNow(now);
		const l = fade.step(Math.min(dt, 0.1));
		if (ctx && drawOn && painter && cssW > 0) {
			ctx.clearRect(0, 0, cssW, cssH);
			painter.paint(ctx, cssW, cssH, engine, c, l);
		}
		const fading = from !== null || fade.busy;
		const moving = !engine.idle || !(painter?.settled ?? true) || fading;
		if (moving && visible) raf = requestAnimationFrame(frame);
		else last = 0;
	}

	/** Make sure a frame comes (the loop stops by itself once nothing moves). */
	function kick() {
		if (!raf && !destroyed && typeof requestAnimationFrame !== 'undefined') raf = requestAnimationFrame(frame);
	}

	function onVisibility() {
		visible = document.visibilityState === 'visible';
		last = 0;
		if (visible) kick();
	}

	let ro: ResizeObserver | null = null;
	onMount(() => {
		size();
		ro = new ResizeObserver(() => size());
		if (canvas) ro.observe(canvas);
		document.addEventListener('visibilitychange', onVisibility);
	});
	onDestroy(() => {
		destroyed = true;
		if (raf) cancelAnimationFrame(raf);
		raf = 0;
		ro?.disconnect();
		if (typeof document !== 'undefined') document.removeEventListener('visibilitychange', onVisibility);
	});
</script>

<canvas bind:this={canvas} class="pointer-events-none absolute inset-0 h-full w-full {on ? '' : 'invisible'}" aria-hidden="true" data-visualizer={style}></canvas>
