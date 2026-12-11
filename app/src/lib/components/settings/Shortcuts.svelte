<script lang="ts" module>
	const mac = typeof navigator !== 'undefined' && /Mac|iPhone|iPad/.test(navigator.platform);
	const mod = mac ? '⌘' : 'Ctrl';
	/** The web player's keyboard shortcuts (see lib/shortcuts.ts), as key caps and what they do. */
	export const SHORTCUTS: readonly (readonly [string[], string])[] = [
		[['Space'], 'Play or pause'],
		[['←', '→'], 'Seek 5 seconds'],
		[['Shift', '←'], 'Previous song'],
		[['Shift', '→'], 'Next song'],
		[[mac ? '⌃' : 'Ctrl', '↑'], 'Volume up'],
		[[mac ? '⌃' : 'Ctrl', '↓'], 'Volume down'],
		[['F'], 'Full screen'],
		[['V'], 'Visualizer style (in full screen)'],
		[['L'], 'Lyrics (in full screen)'],
		[[mod, 'K'], 'Search'],
		[[mod, ','], 'Settings']
	];
</script>

<script lang="ts">
	// Key caps and what each does; `short` keeps the first few for the first-run screen.
	let { short = false, class: cls = '' }: { short?: boolean; class?: string } = $props();
	const rows = $derived(short ? SHORTCUTS.filter((_, i) => [0, 1, 2, 3, 6, 9].includes(i)) : SHORTCUTS);
</script>

<dl class="grid grid-cols-[minmax(0,1fr)_auto] gap-x-4 gap-y-2.5 {cls}">
	{#each rows as [keys, what] (what)}
		<dt class="text-body text-fg-2">{what}</dt>
		<dd class="flex items-center justify-end gap-1">
			{#each keys as k, i (i)}<kbd class="key">{k}</kbd>{/each}
		</dd>
	{/each}
</dl>

<style>
	.key {
		display: inline-grid;
		place-items: center;
		min-width: 26px;
		height: 26px;
		padding-inline: 7px;
		border-radius: var(--radius-xs);
		background: var(--m-high);
		box-shadow:
			inset 0 -2px 0 color-mix(in srgb, var(--m-fg) 10%, transparent),
			inset 0 0 0 1px var(--m-line);
		color: var(--m-fg);
		font-family: inherit;
		font-size: 12px;
		font-weight: 600;
		line-height: 1;
	}
</style>
