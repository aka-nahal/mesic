<script lang="ts" module>
	export interface RankItem {
		key: string | number;
		title: string;
		subtitle?: string;
		coverId: string | null;
		href?: string;
		onclick?: () => void;
		/** Right column: "42 min", "12 plays". */
		value?: string;
		/** Highlight (the song playing now). */
		active?: boolean;
	}
</script>

<script lang="ts">
	// Ranked rows for Wrapped (artists, songs): big rank number, art, title, value.
	import Cover from '../Cover.svelte';
	import EqBars from '../EqBars.svelte';
	import Icon from '../Icon.svelte';
	import { playback } from '$lib/playback.svelte';

	let { items, start = 1, round = false, label }: { items: RankItem[]; start?: number; round?: boolean; label: string } = $props();
	const rowCls = 'group flex w-full items-center gap-4 rounded-sm px-2 py-2 text-left transition-colors hover:bg-fg/6';
</script>

<ol class="flex flex-col" aria-label={label}>
	{#each items as it, i (it.key)}
		<li>
			{#if it.href}
				<a href={it.href} class={rowCls}>{@render inner(it, start + i)}</a>
			{:else}
				<button type="button" onclick={it.onclick} class={rowCls} aria-label="Play {it.title}">{@render inner(it, start + i)}</button>
			{/if}
		</li>
	{/each}
</ol>

{#snippet inner(it: RankItem, rank: number)}
	<span class="w-9 shrink-0 text-right text-headline tabular-nums {rank <= 3 ? 'text-accent-strong' : 'text-fg-3'}">{rank}</span>
	<span class="relative shrink-0">
		<Cover id={it.coverId} size={128} radius={round ? 'full' : 'art-sm'} class="h-14 w-14" />
		{#if !it.href}
			<span class="absolute inset-0 grid place-items-center bg-black/45 text-white opacity-0 transition-opacity group-hover:opacity-100 {round ? 'rounded-full' : 'rounded-art-sm'}" aria-hidden="true"><Icon name="play" size={24} /></span>
		{/if}
	</span>
	<span class="min-w-0 flex-1">
		<span class="block truncate text-body-strong {it.active ? 'text-accent-strong' : ''}">{it.title}</span>
		{#if it.subtitle}<span class="block truncate text-body-sm text-fg-2">{it.subtitle}</span>{/if}
	</span>
	{#if it.active}<EqBars playing={playback.playing} size={14} />{/if}
	{#if it.value}<span class="numeric shrink-0">{it.value}</span>{/if}
{/snippet}
