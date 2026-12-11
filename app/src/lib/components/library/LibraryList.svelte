<script lang="ts">
	// Library's list view: 64 px rows (art, name, "Playlist · owner · 12 songs"), a play button on
	// hover (not for artists), and an optional leading row (Liked Songs).
	import type { Snippet } from 'svelte';
	import { playlistKind, songCount } from '$lib/playlists';
	import { playback } from '$lib/playback.svelte';
	import type { Item } from '$lib/types';
	import Cover from '../Cover.svelte';
	import EqBars from '../EqBars.svelte';
	import Icon from '../Icon.svelte';
	import Mosaic from '../Mosaic.svelte';
	import PlaylistCover from '../PlaylistCover.svelte';
	import { itemHref, itemTitle, playItem, playingFrom } from '../home/QuickPicks.svelte';

	let { items, lead }: { items: Item[]; lead?: Snippet } = $props();

	const sub = (it: Item) =>
		it.kind === 'playlist'
			? `${playlistKind(it)} · ${it.owner} · ${songCount(it.track_count)}`
			: it.kind === 'album'
				? `Album · ${it.artist}${it.year ? ` · ${it.year}` : ''}`
				: it.kind === 'artist'
					? `Artist · ${it.album_count} ${it.album_count === 1 ? 'album' : 'albums'}`
					: '';
</script>

<ul class="flex flex-col">
	{#if lead}{@render lead()}{/if}
	{#each items as it (`${it.kind}${it.id}`)}
		{@const cur = playingFrom(itemHref(it))}
		<li class="group relative">
			<a href={itemHref(it)} class="flex h-[76px] items-center gap-3 rounded-sm px-2 transition-colors duration-[160ms] hover:bg-fg/6 focus-visible:bg-fg/6">
				{#if it.kind === 'playlist'}
					<PlaylistCover playlist={it} radius="art-sm" class="h-16 w-16 shrink-0" />
				{:else if it.kind === 'mix'}
					<Mosaic ids={it.cover_ids} size={128} radius="art-sm" class="h-16 w-16 shrink-0" />
				{:else}
					<Cover id={it.cover_id} size={128} radius={it.kind === 'artist' ? 'full' : 'art-sm'} class="h-16 w-16 shrink-0" />
				{/if}
				<span class="min-w-0 flex-1 pr-12">
					<span class="block truncate text-body-strong {cur ? 'text-accent-strong' : ''}">{itemTitle(it)}</span>
					<span class="mt-0.5 block truncate text-body-sm text-fg-2">{sub(it)}</span>
				</span>
				{#if cur}<EqBars playing={playback.playing} class="mr-4" />{/if}
			</a>
			{#if it.kind !== 'artist' && !cur}
				<button
					type="button"
					tabindex="-1"
					aria-hidden="true"
					onclick={() => playItem(it, 'home')}
					class="play-btn play-btn-accent absolute top-1/2 right-3 h-10 w-10 -translate-y-1/2 opacity-0 transition-opacity duration-[160ms] group-hover:opacity-100 pointer-coarse:hidden"
				><Icon name="play" size={22} /></button>
			{/if}
		</li>
	{/each}
</ul>
