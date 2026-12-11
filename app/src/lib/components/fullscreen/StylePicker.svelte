<script lang="ts">
	// The style popover on the stage (not a dialog: the stage's keys keep working). Tiles drawn by
	// the real renderers; arrow keys and Enter; Esc or a click outside closes it.
	import { onMount } from 'svelte';
	import StyleTiles from './StyleTiles.svelte';
	import AmbientPill from './AmbientPill.svelte';

	let { onclose, ambient = false, columns = 3, style: pos = '' }: { onclose: () => void; ambient?: boolean; columns?: number; style?: string } = $props();
	let box = $state<HTMLElement>();

	onMount(() => {
		// Focus the chosen tile so arrows work straight away.
		box?.querySelector<HTMLElement>('[role=radio][tabindex="0"]')?.focus();
		const down = (e: PointerEvent) => {
			const t = e.target as Element | null;
			if (box && t && !box.contains(t) && !t.closest('[data-style-button]')) onclose();
		};
		const key = (e: KeyboardEvent) => {
			if (e.key === 'Escape') {
				e.preventDefault();
				e.stopImmediatePropagation();
				onclose();
			}
		};
		document.addEventListener('pointerdown', down, true);
		window.addEventListener('keydown', key, true);
		return () => {
			document.removeEventListener('pointerdown', down, true);
			window.removeEventListener('keydown', key, true);
		};
	});
</script>

<div bind:this={box} data-chrome class="picker absolute z-10 rounded-lg border border-line bg-raised/95 px-4 pt-3 pb-4 shadow-float backdrop-blur-xl" style={pos} role="dialog" aria-label="Visualizer style">
	<div class="mb-3 flex h-6 items-center justify-between gap-3">
		<p class="text-overline text-fg-2 uppercase">Visualizer</p>
		{#if ambient}<AmbientPill />{/if}
	</div>
	<StyleTiles {columns} />
	<p class="mt-3 text-caption text-fg-3">V cycles · Shift+V goes back</p>
</div>

<style>
	.picker {
		animation: m-pop var(--dur-medium) var(--ease-emphasized);
		transform-origin: bottom right;
	}
</style>
