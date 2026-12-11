<script lang="ts">
	// Phone mini player: a palette-tinted card floating above the tab bar. Tap opens Now Playing, a
	// drag up pulls it along (released past the threshold it opens), a swipe sideways skips.
	import { playback } from '$lib/playback.svelte';
	import { openSheet, ui } from '$lib/ui.svelte';
	import Cover from './Cover.svelte';
	import Icon from './Icon.svelte';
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
	const progress = $derived(t?.duration_ms ? Math.min(100, (playback.positionMs / t.duration_ms) * 100) : 0);
</script>

{#if t}
	<div class="mx-auto w-full max-w-[640px] px-2">
		<div
			class="card relative min-h-16 touch-none overflow-hidden rounded-md shadow-float select-none {dx ? '' : 'settle'}"
			style="transform: translateX({dx * 0.6}px); opacity: {1 - Math.min(0.5, Math.abs(dx) / 400)}"
			role="presentation"
			onpointerdown={down}
			onpointermove={move}
			onpointerup={up}
			onpointercancel={up}
			onclickcapture={clickCapture}
		>
			<div class="flex min-h-16 items-center gap-1 py-2.5 pr-1 pl-2.5">
				<button type="button" onclick={() => openSheet()} class="flex min-w-0 flex-1 items-center gap-3 rounded-sm text-left" aria-label="Now playing: {t.title} by {t.artist}">
					<Cover id={t.cover_id} size={96} radius="art-sm" class="h-11 w-11 shrink-0" />
					{#key t.id}
						<span class="meta min-w-0">
							<span class="block truncate text-[14px] font-semibold">{t.title}</span>
							<span class="block truncate text-[13px] text-fg/70">{t.artist}</span>
						</span>
					{/key}
				</button>
				<button type="button" onclick={() => playback.toggle()} aria-label={playback.playing ? 'Pause' : 'Play'} class="grid h-11 w-11 shrink-0 place-items-center rounded-full text-fg">
					{#if playback.buffering && playback.playing}
						<span class="spin h-5 w-5 rounded-full border-2 border-fg border-t-transparent" aria-hidden="true"></span>
					{:else}
						<Icon name={playback.playing ? 'pause' : 'play'} size={30} />
					{/if}
				</button>
				<button type="button" onclick={() => playback.next()} aria-label="Next" class="grid h-11 w-11 shrink-0 place-items-center rounded-full text-fg"><Icon name="next" size={28} /></button>
			</div>
			<div class="absolute inset-x-2.5 bottom-1 h-[2px] overflow-hidden rounded-full bg-fg/15" aria-hidden="true">
				<div class="h-full rounded-full bg-accent" style="width: {progress}%"></div>
			</div>
		</div>
	</div>
{/if}

<style>
	.card {
		background: color-mix(in srgb, var(--pal-backdrop) 75%, var(--m-raised));
	}
	.card.settle {
		transition:
			transform var(--dur-medium) var(--ease-soft),
			opacity var(--dur-medium);
	}
	.meta {
		animation: m-fade-in var(--dur-medium) var(--ease-standard);
	}
	.spin {
		animation: m-spin 0.8s linear infinite;
	}
	@media (prefers-reduced-motion: reduce) {
		.card.settle {
			transition: none;
		}
	}
</style>
