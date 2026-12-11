<script lang="ts" module>
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { toastError } from '$lib/toast.svelte';
	import type { Item, PlayFrom } from '$lib/types';

	export const itemTitle = (it: Item) => (it.kind === 'album' || it.kind === 'track' || it.kind === 'mix' ? it.title : it.name);
	export const itemHref = (it: Item) => (it.kind === 'track' ? `/album/${it.album_id}` : `/${it.kind}/${it.id}`);

	/** Play an album, playlist, mix, artist (radio-free: their albums) or song from the start. */
	export async function playItem(it: Item, kind: PlayFrom['kind'] = 'home') {
		try {
			if (it.kind === 'track') return void (await playback.playTracks([it], 0, false, { kind, title: it.title }));
			if (it.kind === 'mix') return void (await playback.playTracks(it.tracks, 0, false, { kind: 'mix', title: it.title, href: itemHref(it) }));
			if (it.kind === 'album') {
				const a = await api.album(it.id);
				return void (await playback.playTracks(a.tracks, 0, false, { kind: 'album', title: it.title, href: itemHref(it) }));
			}
			if (it.kind === 'playlist') {
				const p = await api.playlist(it.id);
				return void (await playback.playTracks(p.tracks, 0, false, { kind: 'playlist', title: it.name, href: itemHref(it) }));
			}
			const { albums } = await api.artist(it.id);
			const all = (await Promise.all(albums.slice(0, 12).map((a) => api.album(a.id)))).flatMap((x) => x.tracks);
			await playback.playTracks(all, 0, false, { kind: 'artist', title: it.name, href: itemHref(it) });
		} catch (e) {
			toastError(e);
		}
	}

	/** The queue was started from `href` (album, playlist, mix page). */
	export const playingFrom = (href: string) => !!playback.current && playback.from?.href === href;
</script>

<script lang="ts">
	// Home's quick picks: compact tiles for Liked Songs and what you were playing. 2 columns on
	// phones (6 tiles), 3 on narrow desktops (6), 4 from 1280 (8). Hover shows a pink play disc.
	import type { Snippet } from 'svelte';
	import Cover from '../Cover.svelte';
	import EqBars from '../EqBars.svelte';
	import Icon from '../Icon.svelte';
	import Mosaic from '../Mosaic.svelte';
	import PlaylistCover from '../PlaylistCover.svelte';

	let { items }: { items: Item[] } = $props();
	const likedFrom = $derived(!!playback.current && playback.from?.kind === 'liked');
</script>

{#snippet tile(href: string, title: string, current: boolean, extra: string, art: Snippet, onplay?: () => void)}
	<li class="group relative {extra}">
		<a {href} class="press flex h-16 items-center gap-3 overflow-hidden rounded-sm bg-fg/6 pr-3 transition-colors duration-[160ms] hover:bg-fg/10 focus-visible:bg-fg/10" aria-label={title}>
			<span class="h-16 w-16 shrink-0 overflow-hidden">{@render art()}</span>
			<span class="line-clamp-2 min-w-0 flex-1 text-[14px] leading-tight font-bold {current ? 'text-accent-strong' : ''}">{title}</span>
			{#if current}<EqBars playing={playback.playing} size={14} />{/if}
		</a>
		{#if onplay && !current}
			<button
				type="button"
				tabindex="-1"
				aria-hidden="true"
				onclick={onplay}
				class="play-btn play-btn-accent absolute top-1/2 right-3 hidden h-9 w-9 -translate-y-1/2 opacity-0 transition-opacity duration-[160ms] group-hover:opacity-100 desk:grid"
			><Icon name="play" size={20} /></button>
		{/if}
	</li>
{/snippet}

{#snippet likedArt()}
	<span class="grid h-full w-full place-items-center" style="background: var(--grad-signature)"><Icon name="heart-fill" size={26} class="text-white" /></span>
{/snippet}

<ul class="grid grid-cols-2 gap-2 desk:grid-cols-3 wide:grid-cols-4" aria-label="Quick picks">
	{@render tile('/library?tab=liked', 'Liked Songs', likedFrom, '', likedArt)}
	{#each items as it, i (`${it.kind}${it.id}`)}
		{#snippet art()}
			{#if it.kind === 'mix'}
				<Mosaic ids={it.cover_ids} size={128} radius="none" class="h-full w-full" />
			{:else if it.kind === 'playlist'}
				<PlaylistCover playlist={it} radius="none" class="h-full w-full" />
			{:else}
				<Cover id={it.cover_id} size={128} radius={it.kind === 'artist' ? 'full' : 'none'} class="h-full w-full" />
			{/if}
		{/snippet}
		{@render tile(itemHref(it), itemTitle(it), playingFrom(itemHref(it)), i >= 5 ? 'hidden wide:block' : '', art, () => playItem(it))}
	{/each}
</ul>
