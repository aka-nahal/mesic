<script lang="ts">
	// Search's top result: a big card lit by its artwork's palette, with the kind tag and a pink
	// play disc (on hover on desktop, always on touch screens).
	import type { Item } from '$lib/types';
	import { usePalette } from '$lib/palette.svelte';
	import Cover from '../Cover.svelte';
	import Icon from '../Icon.svelte';
	import Mosaic from '../Mosaic.svelte';
	import PlaylistCover from '../PlaylistCover.svelte';
	import { itemHref, itemTitle, playItem, playingFrom } from '../home/QuickPicks.svelte';
	import { playback } from '$lib/playback.svelte';

	let { item }: { item: Item } = $props();
	const coverId = $derived(item.kind === 'mix' ? item.cover_ids[0] : item.kind === 'playlist' ? null : item.cover_id);
	const pal = usePalette(() => coverId);
	const kind = $derived(item.kind === 'track' ? 'Song' : item.kind);
	const sub = $derived(
		item.kind === 'track' ? `${item.artist} · ${item.album}` : item.kind === 'album' ? `${item.artist}${item.year ? ` · ${item.year}` : ''}` : item.kind === 'artist' ? `${item.album_count} ${item.album_count === 1 ? 'album' : 'albums'}` : item.kind === 'playlist' ? `By ${item.owner} · ${item.track_count} songs` : item.description
	);
	const current = $derived(item.kind === 'track' ? playback.current?.id === item.id : playingFrom(itemHref(item)));
	function play() {
		if (current) return void playback.toggle();
		void playItem(item, 'search');
	}
</script>

<div class="top group relative overflow-hidden rounded-lg p-5" style="{pal.vars}; background: linear-gradient(150deg, color-mix(in srgb, var(--pal-backdrop) 85%, var(--m-high)) 0%, color-mix(in srgb, var(--pal-deep) 45%, var(--m-high)) 100%)">
	<a href={itemHref(item)} class="block rounded-md" aria-label="{itemTitle(item)}, {kind}">
		<span class="block h-[120px] w-[120px] overflow-hidden shadow-art {item.kind === 'artist' ? 'rounded-full' : 'rounded-art'}" style="--art-tint: color-mix(in srgb, var(--pal-glow) 45%, transparent)">
			{#if item.kind === 'mix'}
				<Mosaic ids={item.cover_ids} size={240} radius="none" class="h-full w-full" />
			{:else if item.kind === 'playlist'}
				<PlaylistCover playlist={item} radius="none" class="h-full w-full" />
			{:else}
				<Cover id={item.cover_id} size={240} radius="none" class="h-full w-full" />
			{/if}
		</span>
		<span class="mt-5 block truncate pr-16 text-headline" title={itemTitle(item)}>{itemTitle(item)}</span>
		<span class="mt-2 flex min-w-0 items-center gap-2 pr-16 text-body-sm text-fg-2">
			<span class="tag shrink-0 bg-fg text-bg" style="box-shadow: none">{kind}</span>
			<span class="truncate">{sub}</span>
		</span>
	</a>
	{#if item.kind !== 'artist'}
		<button
			type="button"
			onclick={play}
			aria-label={current && playback.playing ? 'Pause' : `Play ${itemTitle(item)}`}
			class="play-btn play-btn-accent absolute right-5 bottom-5 h-14 w-14 transition duration-[280ms] ease-emphasized pointer-fine:translate-y-2 pointer-fine:opacity-0 group-hover:translate-y-0 group-hover:opacity-100 group-focus-within:translate-y-0 group-focus-within:opacity-100 {current ? '!translate-y-0 !opacity-100' : ''}"
		><Icon name={current && playback.playing ? 'pause' : 'play'} size={30} /></button>
	{/if}
</div>
