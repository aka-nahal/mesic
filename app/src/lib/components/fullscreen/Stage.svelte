<script lang="ts">
	// The full-screen player: an always-dark stage over everything with the song's artwork, its
	// title, lyrics or what's next, and visuals that move with the music. The controls fade away
	// while it plays. Layers, bottom up:
	//   backdrop (artwork colours) · vignette · visualizer · artwork and text · top bar · dock ·
	//   a thin progress line while the controls are hidden · the style picker
	// The layout mounts it while `fullscreen.on` (lib/fullscreen.svelte.ts handles the browser's
	// full screen, history and the wake lock).
	import { onMount } from 'svelte';
	import { fade } from 'svelte/transition';
	import { fullscreen, toggleStageLyrics, toggleStageUpNext } from '$lib/fullscreen.svelte';
	import { nowLyrics } from '$lib/nowlyrics.svelte';
	import { paletteVars, visualColors } from '$lib/palette';
	import { playback } from '$lib/playback.svelte';
	import { settings } from '$lib/settings.svelte';
	import { theme } from '$lib/theme.svelte';
	import { computeStage, centerX, centerY, place, NO_INSETS, type Insets } from '$lib/visualizer/geometry';
	import { cycleStyle, visualizer } from '$lib/visualizer/settings.svelte';
	import type { StageLayout } from '$lib/visualizer/styles';
	import type { VisualizerEngine } from '$lib/visualizer/signal';
	import IdleChrome from './IdleChrome.svelte';
	import StageContent, { type StagePanel } from './StageContent.svelte';
	import StageDock from './StageDock.svelte';
	import StagePicker from './StylePicker.svelte';
	import StageTop from './StageTop.svelte';
	import StageButton from './StageButton.svelte';
	import Visualizer from './Visualizer.svelte';
	import { exitFullscreen } from '$lib/fullscreen.svelte';
	import { confirmState } from '$lib/confirm.svelte';
	import { ui } from '$lib/ui.svelte';

	const t = $derived(playback.current);
	const playing = $derived(playback.playing);
	const calm = $derived(visualizer.calm || theme.reducedMotion);
	const hasLyrics = $derived(!!nowLyrics.lyrics);
	const coarse = typeof matchMedia !== 'undefined' && matchMedia('(pointer: coarse)').matches;

	// ---------- size and safe areas ----------
	let w = $state(typeof innerWidth === 'number' ? innerWidth : 1280);
	let h = $state(typeof innerHeight === 'number' ? innerHeight : 800);
	let safe = $state<Insets>(NO_INSETS);
	let probe = $state<HTMLElement>();
	function measureSafe() {
		if (!probe) return;
		const s = getComputedStyle(probe);
		const n = (v: string) => parseFloat(v) || 0;
		safe = { top: n(s.paddingTop), right: n(s.paddingRight), bottom: n(s.paddingBottom), left: n(s.paddingLeft) };
	}

	// ---------- layout ----------
	const phone = $derived(w < 600 ? h >= w : h < 500 && w > h);
	const focus = $derived((fullscreen.lyrics && hasLyrics) || (phone && fullscreen.upNext));
	const panel = $derived<StagePanel>(fullscreen.lyrics && hasLyrics ? 'lyrics' : fullscreen.upNext ? 'upNext' : hasLyrics ? 'lyrics' : 'none');
	const g = $derived(computeStage(w, h, safe, { lyricsFocus: focus, hasSide: !phone && panel !== 'none', twoPanels: hasLyrics && !fullscreen.upNext }));
	const dockBeside = $derived(g.dock.l > 1);
	const layout = $derived<StageLayout>({
		focus: g.art,
		avoid: g.meta,
		// A dock beside the art (phone landscape) is kept clear like text; a full-width one ends the room.
		bounds: { l: 0, t: g.topBar?.b ?? 0, r: w, b: dockBeside ? h : g.dock.t },
		text: [
			g.meta,
			...(g.side && t && panel !== 'none' ? [g.side] : []),
			...(g.side2 && t ? [g.side2] : []),
			...(dockBeside ? [g.dock] : [])
		],
		intensity: g.focus ? 0.55 : 1
	});
	const colors = $derived(visualColors(theme.nowPalette));
	const vars = $derived(paletteVars(theme.nowPalette, 'dark'));

	// ---------- chrome, picker ----------
	let chromeVisible = $state(true);
	let chrome = $state<IdleChrome>();
	let picker = $state<'top' | 'dock' | null>(null);
	let missing = $state(false);
	const togglePicker = (at: 'top' | 'dock') => (picker = picker === at ? null : at);
	const pickerStyle = $derived.by(() => {
		const right = w - g.dock.r;
		if (picker === 'top' && g.topBar) return `right: ${right}px; top: ${g.topBar.b + 8}px`;
		if (g.mode === 'phoneLandscape') return `right: ${right}px; top: ${safe.top + 8}px; max-height: ${h - safe.top - 16}px; overflow-y: auto`;
		if (g.phoneDock) return `left: 50%; translate: -50% 0; bottom: ${h - g.dock.t + 12}px`;
		return `right: ${right}px; bottom: ${h - g.dock.t + 12}px`;
	});

	// ---------- the artwork breathes with the lows (Halo, not calm) ----------
	let artEl = $state<HTMLElement>();
	const pulse = $derived(visualizer.on && visualizer.style === 'halo' && !calm && !g.focus);
	let pulsing = false; // a plain copy for the frame callback (frames can run while the stage fades out)
	function onframe(e: VisualizerEngine) {
		if (artEl) artEl.style.transform = pulsing ? `scale(${1 + 0.015 * e.bass})` : '';
	}
	$effect(() => {
		pulsing = pulse;
		if (!pulse && artEl) artEl.style.transform = '';
	});

	// ---------- keys: V / Shift+V style, L lyrics, Q up next ----------
	function onkeydown(e: KeyboardEvent) {
		if (e.ctrlKey || e.metaKey || e.altKey || e.defaultPrevented) return;
		// A dialog over the stage (the quality sheet, a confirm) has the keys.
		if (ui.modals > 0 || confirmState.open) return;
		const el = e.target as HTMLElement | null;
		if (el && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName)) && (el as HTMLInputElement).type !== 'range') return;
		const k = e.key.toLowerCase();
		if (k === 'v') {
			e.preventDefault();
			cycleStyle(e.shiftKey ? -1 : 1);
		} else if (k === 'l' && !e.shiftKey) {
			if (!hasLyrics) return;
			e.preventDefault();
			toggleStageLyrics();
		} else if (k === 'q' && !e.shiftKey) {
			e.preventDefault();
			toggleStageUpNext();
		} else return;
		chrome?.poke();
	}

	// Background: double-click leaves (desktop); a tap hides the controls (touch).
	function onbgclick() {
		if (coarse && chromeVisible) chrome?.hideNow();
	}

	let root = $state<HTMLElement>();
	onMount(() => {
		measureSafe();
		// A field left focused under the stage would swallow its keys.
		if (document.activeElement instanceof HTMLElement && !root?.contains(document.activeElement)) document.activeElement.blur();
		root?.focus({ preventScroll: true });
	});
</script>

<svelte:window onkeydown={onkeydown} onresize={measureSafe} />

<div
	bind:this={root}
	bind:clientWidth={w}
	bind:clientHeight={h}
	class="stage fixed inset-0 z-[60] overflow-hidden text-fg outline-none select-none"
	style="{vars}; background: {settings.trueBlack ? '#000' : '#0b0b10'}"
	data-theme="dark"
	data-black={settings.trueBlack ? '' : undefined}
	role="dialog"
	aria-modal="true"
	aria-label="Full screen player"
	tabindex="-1"
	transition:fade={{ duration: theme.reducedMotion ? 160 : 280 }}
>
	<div bind:this={probe} class="probe pointer-events-none invisible fixed inset-0" aria-hidden="true"></div>
	<IdleChrome bind:this={chrome} active={playing && !!t} hold={picker !== null} bind:visible={chromeVisible}>
		<!-- 0 backdrop: artwork colours; the glow drifts only while music plays -->
		<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
		<div class="absolute inset-0" ondblclick={() => !coarse && exitFullscreen()} onclick={onbgclick}>
			<div class="backdrop absolute inset-0"></div>
			<div class="glow-wrap absolute inset-0 {playing && !theme.reducedMotion ? '' : 'still'}" aria-hidden="true">
				<span class="blob a" style="left: {centerX(g.art)}px; top: {centerY(g.art)}px"></span>
				<span class="blob b"></span>
			</div>
			<!-- 1 vignette -->
			<div class="vignette absolute inset-0"></div>
			<div class="floor absolute inset-x-0 bottom-0 {chromeVisible ? 'lit' : ''}"></div>
			<div class="ceiling absolute inset-x-0 top-0 {chromeVisible ? '' : 'opacity-0'}"></div>
		</div>

		<!-- 2 visualizer -->
		<Visualizer style={visualizer.style} on={visualizer.on} {calm} {colors} {layout} bind:missing {onframe} />

		<!-- a soft shade behind a title that sits over the visuals -->
		{#if visualizer.on && g.centered}
			{@const sw = Math.min(g.meta.r - g.meta.l, g.titleSize * 16) + 160}
			{@const sh = (g.meta.b - g.meta.t) + 100}
			<div class="shade pointer-events-none absolute" style="left: {centerX(g.meta) - sw / 2}px; top: {centerY(g.meta) - sh / 2}px; width: {sw}px; height: {sh}px"></div>
		{/if}

		<!-- 3 artwork, title, lyrics / up next -->
		<div class="content absolute inset-0 pointer-events-none">
			<StageContent {g} {panel} bind:artEl />
		</div>

		<!-- 4 top bar -->
		{#if g.topBar}
			<div class="chrome absolute {chromeVisible ? '' : 'gone'}" style={place(g.topBar)} data-chrome inert={!chromeVisible}>
				<StageTop ambient={missing && visualizer.on} showStyle={!g.phoneDock} touch={g.phone} onstyle={() => togglePicker('top')} />
			</div>
		{:else}
			<div class="chrome absolute {chromeVisible ? '' : 'gone'}" style="top: {g.meta.t - 4}px; right: {w - g.dock.r}px" data-chrome inert={!chromeVisible}>
				<StageButton icon="fullscreen-exit" label="Exit full screen" size={40} touch onclick={exitFullscreen} />
			</div>
		{/if}

		<!-- 5 dock -->
		<div class="chrome absolute {chromeVisible ? '' : 'gone'}" style={place(g.dock)} data-chrome inert={!chromeVisible}>
			<StageDock {g} {hasLyrics} ambient={missing && visualizer.on} onstyle={() => togglePicker('dock')} />
		</div>

		<!-- 6 progress while the controls are hidden -->
		<div class="progress pointer-events-none absolute inset-x-0 bottom-0 h-0.5 {chromeVisible ? 'opacity-0' : ''}" aria-hidden="true">
			<div class="h-full bg-accent/70" style="width: {t?.duration_ms ? Math.min(100, (playback.positionMs / t.duration_ms) * 100) : 0}%"></div>
		</div>

		{#if picker}
			<StagePicker onclose={() => (picker = null)} ambient={missing && visualizer.on} columns={w < 480 ? 2 : 3} style={pickerStyle} />
		{/if}
	</IdleChrome>
</div>

<style>
	.stage {
		transition:
			--pal-backdrop var(--dur-colour) var(--ease-standard),
			--pal-deep var(--dur-colour) var(--ease-standard),
			--pal-glow var(--dur-colour) var(--ease-standard);
	}
	.probe {
		padding: env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left);
	}
	/* The artwork's colours at 92 %, over the stage colour (tone ≤ 26: never bright). */
	.backdrop {
		background: linear-gradient(
			180deg,
			color-mix(in srgb, var(--pal-backdrop) 92%, #0b0b10) 0%,
			color-mix(in srgb, var(--pal-deep) 92%, #0b0b10) 100%
		);
	}
	.glow-wrap {
		overflow: hidden;
	}
	.blob {
		position: absolute;
		border-radius: 999px;
		background: radial-gradient(closest-side, color-mix(in srgb, var(--pal-glow) 42%, transparent), transparent);
		pointer-events: none;
	}
	.blob.a {
		width: 90vmin;
		height: 90vmin;
		margin: -45vmin 0 0 -45vmin;
		animation: m-drift-a 24s ease-in-out infinite;
	}
	.blob.b {
		right: -20vmin;
		bottom: -30vmin;
		width: 80vmin;
		height: 80vmin;
		opacity: 0.6;
		animation: m-drift-b 31s ease-in-out infinite;
	}
	.still .blob {
		animation-play-state: paused;
	}
	.vignette {
		background: radial-gradient(farthest-corner, transparent 0%, transparent 55%, rgb(0 0 0 / 0.45) 100%);
	}
	.floor {
		height: 34%;
		background: linear-gradient(180deg, transparent, rgb(0 0 0 / 0.25));
		transition: background var(--dur-slow);
	}
	.floor.lit {
		background: linear-gradient(180deg, transparent, rgb(0 0 0 / 0.55));
	}
	.ceiling {
		height: 16%;
		background: linear-gradient(180deg, rgb(0 0 0 / 0.35), transparent);
		transition: opacity var(--dur-fast);
	}
	.shade {
		/* A soft dark pool behind the title block, with no edge. */
		background: radial-gradient(closest-side, rgb(0 0 0 / 0.42), rgb(0 0 0 / 0.18) 60%, transparent);
	}
	.content {
		animation: stage-in var(--dur-slow) var(--ease-emphasized);
	}
	@keyframes stage-in {
		from {
			transform: translateY(2%) scale(0.96);
		}
	}
	.chrome {
		transition: opacity var(--dur-fast) ease-out;
	}
	.chrome.gone {
		opacity: 0;
		transition-duration: var(--dur-slow);
	}
	.progress {
		transition: opacity var(--dur-slow);
	}
	@media (prefers-reduced-motion: reduce) {
		.blob {
			animation: none;
		}
		.content {
			animation: none;
		}
	}
</style>
