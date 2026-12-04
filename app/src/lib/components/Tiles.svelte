<script lang="ts">
	import type { Item } from '$lib/types';
	import Cover from './Cover.svelte';
	import { playback } from '$lib/playback.svelte';

	let { items }: { items: Item[] } = $props();
	const title = (it: Item) => (it.kind === 'album' || it.kind === 'track' ? it.title : it.name);
	const sub = (it: Item) => (it.kind === 'album' || it.kind === 'track' ? it.artist : it.kind === 'playlist' ? it.owner : 'Artist');
</script>

{#snippet tile(it: Item)}
	<Cover id={it.cover_id} class="aspect-square w-32 {it.kind === 'artist' ? 'rounded-full' : ''}" />
	<div class="mt-1 truncate text-sm">{title(it)}</div>
	<div class="truncate text-xs text-neutral-400">{sub(it)}</div>
{/snippet}

<div class="flex gap-3 overflow-x-auto pb-2">
	{#each items as it, i (`${it.kind}${it.id}:${i}`)}
		{#if it.kind === 'track'}
			<button class="w-32 shrink-0 text-left" onclick={() => playback.playTracks([it])} aria-label="Play {it.title}">{@render tile(it)}</button>
		{:else}
			<a href="/{it.kind}/{it.id}" class="w-32 shrink-0">{@render tile(it)}</a>
		{/if}
	{/each}
</div>
