<script lang="ts">
	// Narrow screens: a floating card above the tab bar. Tap opens the player sheet, a drag up
	// pulls the sheet along (released past the threshold it opens), a swipe left/right skips.
	import { playback } from '$lib/playback.svelte';
	import { connect } from '$lib/connect.svelte';
	import { openSheet, ui } from '$lib/ui.svelte';
	import Cover from './Cover.svelte';
	import Icon from './Icon.svelte';
	import { isTauri } from '$lib/platform';
	const t = $derived(playback.current);

	let g: { x: number; y: number; t: number } | null = null;
	let axis: 'x' | 'y' | null = null;
	let dx = $state(0);
	let moved = false;

	function down(e: PointerEvent) {
		if (e.button !== 0) return;
		g = { x: e.clientX, y: e.clientY, t: performance.now() };
		axis = null;
		moved = false;
	}
	function move(e: PointerEvent) {
		if (!g) return;
		const mx = e.clientX - g.x, my = e.clientY - g.y;
		if (!axis) {
			if (Math.abs(mx) > 10 && Math.abs(mx) > Math.abs(my)) axis = 'x';
			else if (my < -10 && -my > Math.abs(mx)) axis = 'y';
			else if (my > 10) return void (g = null);
			else return;
			moved = true;
			(e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
		}
		if (axis === 'x') dx = mx;
		else ui.sheetPeek = Math.max(0, -my);
	}
	function up() {
		if (!g) return;
		if (axis === 'x') {
			if (dx < -60) playback.next();
			else if (dx > 60) playback.prev();
			dx = 0;
		} else if (axis === 'y') {
			const peek = ui.sheetPeek ?? 0;
			const v = peek / Math.max(1, performance.now() - g.t);
			if (peek > innerHeight * 0.18 || v > 0.5) openSheet();
			ui.sheetPeek = null;
		}
		g = null;
		axis = null;
		// the click that may follow this pointerup comes first; then taps count again
		setTimeout(() => (moved = false));
	}
	/** A drag is not a tap: swallow the click that follows it. */
	function clickCapture(e: MouseEvent) {
		if (!moved) return;
		moved = false;
		e.preventDefault();
		e.stopPropagation();
	}
</script>

{#if t}
	<div class="mx-auto w-full max-w-3xl px-3 pb-2">
		<div
			class="card relative touch-none overflow-hidden rounded-[22px] border border-line bg-white/90 shadow-pink-lg backdrop-blur-md select-none {dx ? '' : 'settle'}"
			style="transform: translateX({dx * 0.6}px); opacity: {1 - Math.min(0.5, Math.abs(dx) / 400)}"
			role="presentation"
			onpointerdown={down}
			onpointermove={move}
			onpointerup={up}
			onpointercancel={up}
			onclickcapture={clickCapture}
		>
			<div class="flex items-center gap-2 py-2 pr-2 pl-2">
				<button onclick={() => openSheet()} class="flex min-w-0 flex-1 items-center gap-3 rounded-2xl text-left" aria-label="Open now playing">
					<Cover id={t.cover_id} size={96} class="h-11 w-11 shrink-0 shadow-pink" />
					<span class="min-w-0">
						<span class="block truncate text-sm font-bold">{t.title}</span>
						<span class="block truncate text-xs text-muted">{t.artist}</span>
					</span>
				</button>
				{#if isTauri}<button onclick={() => (ui.devicePicker = true)} aria-label="Devices" class="rounded-full p-2 transition-colors hover:bg-mist {connect.isRemote ? 'text-primary' : 'text-muted'}"><Icon name="devices" size={20} /></button>{/if}
				<button onclick={() => playback.toggle()} aria-label={playback.isPlaying ? 'Pause' : 'Play'} class="grid h-10 w-10 place-items-center rounded-full bg-primary text-white shadow-pink transition-colors hover:bg-sea"><Icon name={playback.isPlaying ? 'pause' : 'play'} /></button>
				<button onclick={() => playback.next()} aria-label="Next track" class="rounded-full p-2 transition-colors hover:bg-mist"><Icon name="next" /></button>
			</div>
			{#if playback.remote}
				<a href={playback.remote.label.startsWith('Group') ? '/group' : '/now'} onclick={(e) => { if (!playback.remote?.label.startsWith('Group')) { e.preventDefault(); openSheet(); } }} class="block bg-mist px-4 py-1 text-xs font-semibold text-pink-text">{playback.remote.label}</a>
			{/if}
			<div class="absolute inset-x-5 top-0 h-[3px] overflow-hidden rounded-full bg-tint" aria-hidden="true">
				<div class="h-full rounded-full bg-primary" style="width: {t.duration_ms ? Math.min(100, (playback.pos / t.duration_ms) * 100) : 0}%"></div>
			</div>
		</div>
	</div>
{/if}

<style>
	.card.settle {
		transition:
			transform 0.3s cubic-bezier(0.22, 1, 0.36, 1),
			opacity 0.3s;
	}
	@media (prefers-reduced-motion: reduce) {
		.card.settle {
			transition: none;
		}
	}
</style>
