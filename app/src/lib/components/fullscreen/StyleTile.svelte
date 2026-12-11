<script lang="ts">
	// One look: a still thumbnail drawn once by the real renderer from a fixed signal, and its
	// name. `style` null is "Off". Used by the stage's style picker and Settings → Appearance.
	import { onMount } from 'svelte';
	import { backdrop, visualColors } from '$lib/palette';
	import { theme } from '$lib/theme.svelte';
	import { VisualizerEngine } from '$lib/visualizer/signal';
	import { STYLE_LABEL, type VisualizerStyle } from '$lib/visualizer/settings.svelte';
	import { createPainter, emptyLayout } from '$lib/visualizer/styles';
	import Icon from '../Icon.svelte';

	let {
		style,
		selected,
		focused = false,
		onpick,
		tabindex
	}: { style: VisualizerStyle | null; selected: boolean; focused?: boolean; onpick: () => void; tabindex?: number } = $props();

	const W = 120;
	const H = 72;
	const label = $derived(style ? STYLE_LABEL[style] : 'Off');
	const colors = $derived(visualColors(theme.nowPalette));
	const bg = $derived(backdrop(theme.nowPalette, 'dark'));
	let canvas = $state<HTMLCanvasElement>();
	let el = $state<HTMLButtonElement>();

	function draw() {
		if (!canvas || !style) return;
		const dpr = Math.min(window.devicePixelRatio || 1, 2);
		canvas.width = W * dpr;
		canvas.height = H * dpr;
		const ctx = canvas.getContext('2d');
		if (!ctx) return;
		ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
		ctx.clearRect(0, 0, W, H);
		const layout = emptyLayout();
		// Halo rings a small cover; Bars get the whole floor (a point-sized "cover" up top).
		if (style === 'halo' || style === 'embers') layout.focus = { l: W / 2 - 13, t: H * 0.46 - 13, r: W / 2 + 13, b: H * 0.46 + 13 };
		else if (style === 'bars') layout.focus = { l: W / 2 - 1, t: 0, r: W / 2 + 1, b: 2 };
		createPainter(style).paint(ctx, W, H, VisualizerEngine.preview(), colors, layout);
	}
	onMount(draw);
	$effect(() => {
		void colors;
		draw();
	});
	$effect(() => {
		if (focused) el?.focus();
	});
</script>

<button
	bind:this={el}
	type="button"
	role="radio"
	aria-checked={selected}
	aria-label={style ? `${label} visualizer` : 'Visualizer off'}
	{tabindex}
	onclick={onpick}
	class="tile press relative shrink-0 overflow-hidden rounded-md p-0.5 text-left {selected ? 'is-on' : ''}"
	style="width: {W}px; height: {H}px"
>
	<span class="relative block h-full w-full overflow-hidden rounded-[12px]" style="background: linear-gradient(180deg, {bg}, #0b0b10)">
		{#if style}
			<canvas bind:this={canvas} class="absolute inset-0 h-full w-full" aria-hidden="true"></canvas>
			{#if style === 'halo'}
				<span class="absolute h-[26px] w-[26px] rounded-[4px]" style="left: {W / 2 - 15}px; top: {H * 0.46 - 15}px; background: linear-gradient(135deg, {colors.secondary}, {colors.primary})"></span>
			{/if}
		{:else}
			<span class="absolute inset-0 grid place-items-center pb-3 text-fg-3"><Icon name="eye-off" size={22} /></span>
		{/if}
		<span class="absolute inset-x-0 bottom-0 bg-gradient-to-b from-transparent to-black/70 px-2 pt-3 pb-[5px] text-[12px] font-bold text-white">{label}</span>
	</span>
</button>

<style>
	.tile {
		box-shadow: inset 0 0 0 1px var(--m-line);
		transition: box-shadow var(--dur-fast);
	}
	.tile:hover {
		box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--m-fg) 40%, transparent);
	}
	.tile:focus-visible {
		outline: none;
		box-shadow: inset 0 0 0 2px color-mix(in srgb, var(--m-fg) 70%, transparent);
	}
	.tile.is-on {
		box-shadow:
			inset 0 0 0 2px var(--m-accent),
			0 0 14px rgb(212 42 108 / 0.35);
	}
</style>
