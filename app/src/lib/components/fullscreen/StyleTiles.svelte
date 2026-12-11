<script lang="ts">
	// The five choices (four looks and Off) as tiles in a radio group: arrow keys move, Enter or
	// Space picks. Shared by the stage's picker and Settings → Appearance.
	import { STYLE_CHOICES, chooseStyle, visualizer } from '$lib/visualizer/settings.svelte';
	import StyleTile from './StyleTile.svelte';

	let { columns = 3, label = 'Visualizer style', class: cls = '' }: { columns?: number; label?: string; class?: string } = $props();
	const selected = $derived(visualizer.on ? STYLE_CHOICES.indexOf(visualizer.style) : STYLE_CHOICES.length - 1);
	let focus = $state<number | null>(null);
	const at = $derived(focus ?? selected);

	function onkeydown(e: KeyboardEvent) {
		const n = STYLE_CHOICES.length;
		let to: number | null = null;
		if (e.key === 'ArrowRight') to = (at + 1) % n;
		else if (e.key === 'ArrowLeft') to = (at - 1 + n) % n;
		else if (e.key === 'ArrowDown') to = (at + columns) % n;
		else if (e.key === 'ArrowUp') to = (at - columns + n) % n;
		else if (e.key === 'Home') to = 0;
		else if (e.key === 'End') to = n - 1;
		if (to === null) return;
		e.preventDefault();
		e.stopPropagation();
		focus = to;
	}
</script>

<div role="radiogroup" aria-label={label} tabindex="-1" {onkeydown} class="flex flex-wrap gap-2 {cls}" style="max-width: {columns * 120 + (columns - 1) * 8}px">
	{#each STYLE_CHOICES as s, i (s ?? 'off')}
		<StyleTile style={s} selected={i === selected} focused={focus === i} tabindex={i === at ? 0 : -1} onpick={() => {
			chooseStyle(s);
			focus = i;
		}} />
	{/each}
</div>
