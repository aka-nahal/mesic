<script lang="ts">
	// Cards for albums, artists, playlists, mixes and songs. Hover (or focus) fills the card and
	// slides up a pink play button (not for artists). `layout`: its own scrolling row, a grid, or
	// `inline` (just the cards, for a Shelf's row).
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { toastError } from '$lib/toast.svelte';
	import type { Item } from '$lib/types';
	import Cover from './Cover.svelte';
	import Icon from './Icon.svelte';
	import Mosaic from './Mosaic.svelte';
	import PlaylistCover from './PlaylistCover.svelte';

	let { items, layout = 'row', class: cls = '' }: { items: Item[]; layout?: 'row' | 'grid' | 'inline'; class?: string } = $props();

	const title = (it: Item) => (it.kind === 'album' || it.kind === 'track' || it.kind === 'mix' ? it.title : it.name);
	const sub = (it: Item) =>
		it.kind === 'album' ? `${it.year ? `${it.year} · ` : ''}${it.artist}` : it.kind === 'track' ? it.artist : it.kind === 'playlist' ? `By ${it.owner}` : it.kind === 'mix' ? it.description : 'Artist';
	const href = (it: Item) => `/${it.kind}/${it.id}`;

	async function play(it: Item) {
		try {
			if (it.kind === 'track') return void (await playback.playTracks([it], 0, false, { kind: 'search', title: it.title }));
			if (it.kind === 'mix') return void (await playback.playTracks(it.tracks, 0, false, { kind: 'mix', title: it.title, href: href(it) }));
			if (it.kind === 'album') {
				const a = await api.album(it.id);
				return void (await playback.playTracks(a.tracks, 0, false, { kind: 'album', title: it.title, href: href(it) }));
			}
			if (it.kind === 'playlist') {
				const p = await api.playlist(it.id);
				return void (await playback.playTracks(p.tracks, 0, false, { kind: 'playlist', title: it.name, href: href(it) }));
			}
		} catch (e) {
			toastError(e);
		}
	}
</script>

{#snippet tile(it: Item)}
	<div class="relative">
		{#if it.kind === 'mix'}
			<Mosaic ids={it.cover_ids} class="aspect-square w-full" />
		{:else if it.kind === 'playlist'}
			<PlaylistCover playlist={it} class="aspect-square w-full" />
		{:else}
			<Cover id={it.cover_id} radius={it.kind === 'artist' ? 'full' : 'art'} class="aspect-square w-full" />
		{/if}
	</div>
	<div class="mt-2.5 truncate text-[14px] font-semibold {it.kind === 'artist' ? 'text-center' : ''}">{title(it)}</div>
	<div class="mt-0.5 truncate text-body-sm text-fg-2 {it.kind === 'artist' ? 'text-center' : ''}">{sub(it)}</div>
{/snippet}

{#snippet card(it: Item)}
	<div class="tile group relative shrink-0 rounded-md p-2 transition-colors duration-[160ms] hover:bg-surface focus-within:bg-surface desk:hover:bg-high desk:focus-within:bg-high {layout === 'grid' ? '' : 'w-[var(--tile-w)]'}">
		{#if it.kind === 'track'}
			<button type="button" class="block w-full rounded-art text-left" onclick={() => play(it)} aria-label="Play {it.title}">{@render tile(it)}</button>
		{:else}
			<a href={href(it)} class="block rounded-art" aria-label="{title(it)}, {it.kind}">{@render tile(it)}</a>
		{/if}
		{#if it.kind !== 'artist'}
			<button
				type="button"
				tabindex="-1"
				aria-hidden="true"
				onclick={() => play(it)}
				class="play-btn play-btn-accent absolute right-4 h-11 w-11 translate-y-2 opacity-0 transition duration-[280ms] ease-emphasized group-hover:translate-y-0 group-hover:opacity-100 group-focus-within:translate-y-0 group-focus-within:opacity-100 motion-reduce:translate-y-0"
				style="bottom: 64px"
			><Icon name="play" size={24} /></button>
		{/if}
	</div>
{/snippet}

{#if layout === 'inline'}
	{#each items as it, i (`${it.kind}${it.id}:${i}`)}{@render card(it)}{/each}
{:else if layout === 'grid'}
	<div class="tiles-grid grid gap-2 {cls}">
		{#each items as it, i (`${it.kind}${it.id}:${i}`)}{@render card(it)}{/each}
	</div>
{:else}
	<div class="tiles-row -mx-4 flex gap-2 overflow-x-auto px-2 pb-2 desk:-mx-8 desk:px-6 {cls}">
		{#each items as it, i (`${it.kind}${it.id}:${i}`)}{@render card(it)}{/each}
	</div>
{/if}

<style>
	:global(:root) {
		--tile-w: 140px;
	}
	@media (min-width: 900px) {
		:global(:root) {
			--tile-w: 168px;
		}
	}
	.tiles-grid {
		grid-template-columns: repeat(auto-fill, minmax(var(--tile-w), 1fr));
	}
	.tiles-row {
		scrollbar-width: none;
	}
	.tiles-row::-webkit-scrollbar {
		display: none;
	}
</style>
