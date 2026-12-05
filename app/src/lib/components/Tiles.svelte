<script lang="ts">
	import type { Item } from '$lib/types';
	import Cover from './Cover.svelte';
	import Mosaic from './Mosaic.svelte';
	import Icon from './Icon.svelte';
	import { playback } from '$lib/playback.svelte';

	let { items }: { items: Item[] } = $props();
	const title = (it: Item) => (it.kind === 'album' || it.kind === 'track' || it.kind === 'mix' ? it.title : it.name);
	const sub = (it: Item) =>
		it.kind === 'album' || it.kind === 'track' ? it.artist : it.kind === 'playlist' ? it.owner : it.kind === 'mix' ? it.description : 'Artist';
</script>

{#snippet tile(it: Item)}
	<div class="relative">
		{#if it.kind === 'mix'}
			<Mosaic ids={it.cover_ids} class="aspect-square w-full rounded-card transition-shadow duration-300 group-hover:shadow-pink-lg" />
		{:else}
			<Cover id={it.cover_id} class="aspect-square w-full transition-shadow duration-300 group-hover:shadow-pink-lg {it.kind === 'artist' ? 'rounded-full' : 'rounded-card'}" />
		{/if}
		{#if it.kind === 'track'}
			<span class="absolute right-2 bottom-2 grid h-10 w-10 translate-y-1 place-items-center rounded-full bg-primary text-white opacity-0 shadow-pink transition duration-300 group-hover:translate-y-0 group-hover:opacity-100 group-focus-visible:translate-y-0 group-focus-visible:opacity-100 motion-reduce:transition-none" aria-hidden="true"><Icon name="play" size={22} /></span>
		{/if}
	</div>
	<div class="mt-2 truncate text-sm font-bold {it.kind === 'artist' ? 'text-center' : ''}">{title(it)}</div>
	<div class="truncate text-xs text-muted {it.kind === 'artist' ? 'text-center' : ''}">{sub(it)}</div>
{/snippet}

<div class="-mx-1 flex gap-4 overflow-x-auto px-1 pt-1 pb-3">
	{#each items as it, i (`${it.kind}${it.id}:${i}`)}
		{#if it.kind === 'track'}
			<button class="group w-36 shrink-0 rounded-card text-left lg:w-44" onclick={() => playback.playTracks([it])} aria-label="Play {it.title}">{@render tile(it)}</button>
		{:else}
			<a href="/{it.kind}/{it.id}" class="group w-36 shrink-0 rounded-card lg:w-44">{@render tile(it)}</a>
		{/if}
	{/each}
</div>
