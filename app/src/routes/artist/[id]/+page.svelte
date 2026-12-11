<script lang="ts">
	// Artist: a full-bleed banner of their artwork (blurred, darkened, tinted by its palette) with the
	// round portrait, Start radio and Shuffle all, then their albums, newest first.
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { radio } from '$lib/discovery';
	import { paletteVars } from '$lib/palette';
	import { usePalette } from '$lib/palette.svelte';
	import { playback } from '$lib/playback.svelte';
	import { toast, toastError } from '$lib/toast.svelte';
	import type { Album, Artist } from '$lib/types';
	import { ui, usePanelWash } from '$lib/ui.svelte';
	import Cover from '$lib/components/Cover.svelte';
	import EmptyState from '$lib/components/EmptyState.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Skeleton from '$lib/components/Skeleton.svelte';
	import Tiles from '$lib/components/Tiles.svelte';

	const id = $derived(Number(page.params.id));
	let attempt = $state(0);
	const data = $derived.by(() => {
		void attempt;
		return api.artist(id);
	});
	let coverId = $state<string | null>(null);
	let docTitle = $state('Artist');
	$effect(() => {
		let live = true;
		data.then((d) => live && ((coverId = d.artist.cover_id), (docTitle = d.artist.name))).catch(() => {});
		return () => {
			live = false;
		};
	});
	const pal = usePalette(() => coverId);
	// Desktop: the banner's colours continue under the panel's scrollbar gutter.
	usePanelWash(() => `${paletteVars(pal.palette, 'dark')}; background-image: linear-gradient(180deg, color-mix(in srgb, var(--pal-deep) 80%, #000) 0%, color-mix(in srgb, var(--pal-backdrop) 70%, var(--m-surface)) 70%, var(--m-surface) 100%); background-size: 100% 320px`);
	let busy = $state<'radio' | 'shuffle' | null>(null);

	const newestFirst = (albums: Album[]) => [...albums].sort((a, b) => (b.year ?? 0) - (a.year ?? 0) || a.title.localeCompare(b.title));
	const href = $derived(`/artist/${id}`);

	async function startRadio(a: Artist) {
		busy = 'radio';
		try {
			const tracks = await radio({ artist: a.id });
			if (!tracks.length) return toast('No radio for this artist yet');
			await playback.playTracks(tracks, 0, false, { kind: 'radio', title: `${a.name} radio` });
		} catch (e) {
			toastError(e);
		} finally {
			busy = null;
		}
	}
	async function shuffleAll(a: Artist, albums: Album[]) {
		busy = 'shuffle';
		try {
			const tracks = (await Promise.all(albums.slice(0, 30).map((x) => api.album(x.id)))).flatMap((x) => x.tracks);
			if (!tracks.length) return;
			await playback.playTracks(tracks, Math.floor(Math.random() * tracks.length), true, { kind: 'artist', title: a.name, href });
		} catch (e) {
			toastError(e);
		} finally {
			busy = null;
		}
	}
	const songs = (albums: Album[]) => albums.reduce((s, a) => s + a.track_count, 0);
</script>

<svelte:head><title>{docTitle} · Mesic</title></svelte:head>

{#await data}
	<Skeleton kind="hero" class="pt-10" />
	<Skeleton kind="grid" count={6} class="mt-10" />
{:then { artist, albums }}
	{@const sorted = newestFirst(albums)}
	<section class="relative" style={paletteVars(pal.palette, 'dark')}>
		<!-- Banner: bleeds to the panel's edges (desktop) or the screen's (phone). Desktop text sits on
		     it (white in both themes); on phones it sits below, in the theme's colours. -->
		<div class="banner pointer-events-none absolute overflow-hidden {ui.wide ? 'top-0 -inset-x-8 h-[320px]' : '-inset-x-4 -top-12 h-[308px]'}" aria-hidden="true">
			{#if artist.cover_id}
				<div class="absolute inset-[-60px] opacity-80" style="filter: blur(40px) saturate(1.2)"><Cover id={artist.cover_id} size={300} radius="none" class="h-full w-full" /></div>
			{/if}
			<div class="absolute inset-0 bg-black/25"></div>
			<div class="absolute inset-0" style="background: linear-gradient(180deg, color-mix(in srgb, var(--pal-deep) 55%, transparent) 0%, color-mix(in srgb, var(--pal-backdrop) 60%, transparent) 70%, {ui.wide ? 'var(--m-surface)' : 'var(--m-bg)'} 100%)"></div>
		</div>
		<div class="relative flex gap-6 {ui.wide ? 'flex-row items-end pt-14' : 'flex-col items-center pt-8 text-center'}">
			<div class="shrink-0 overflow-hidden rounded-full shadow-art ring-4 ring-white/10 {ui.wide ? 'h-[200px] w-[200px]' : 'h-[168px] w-[168px]'}" style="--art-tint: color-mix(in srgb, var(--pal-glow) 45%, transparent)">
				<Cover id={artist.cover_id} size={600} radius="full" class="h-full w-full" />
			</div>
			<div class="min-w-0 flex-1 {ui.wide ? 'pb-2 text-white' : ''}">
				<p class="eyebrow flex items-center gap-1.5 {ui.wide ? 'text-white/85' : 'justify-center'}"><Icon name="equalizer" size={15} />Artist</p>
				<h1 class="hero-title mt-2 line-clamp-2 break-words" title={artist.name}>{artist.name}</h1>
				<p class="mt-3 text-body-sm {ui.wide ? 'text-white/80' : 'text-fg-2'}">
					{albums.length} {albums.length === 1 ? 'album' : 'albums'} · {songs(albums)} {songs(albums) === 1 ? 'song' : 'songs'}
				</p>
			</div>
		</div>
		<div class="relative mt-8 flex flex-wrap items-center gap-3 {ui.wide ? '' : 'justify-center'}">
			<button type="button" class="btn btn-primary" onclick={() => startRadio(artist)} disabled={busy === 'radio'}>
				{#if busy === 'radio'}<span class="h-4 w-4 animate-spin rounded-full border-2 border-white/30 border-t-white"></span>{:else}<Icon name="radio" size={20} />{/if}Start radio
			</button>
			{#if albums.length}
				<button type="button" class="btn btn-secondary" onclick={() => shuffleAll(artist, sorted)} disabled={busy === 'shuffle'}>
					{#if busy === 'shuffle'}<span class="h-4 w-4 animate-spin rounded-full border-2 border-fg/30 border-t-fg"></span>{:else}<Icon name="shuffle" size={20} />{/if}Shuffle all
				</button>
			{/if}
		</div>
	</section>

	<section class="mt-12" aria-labelledby="albums-title">
		<p class="eyebrow mb-1">Discography</p>
		<h2 id="albums-title" class="mb-4 text-title-lg">Albums</h2>
		{#if sorted.length}
			<Tiles items={sorted.map((a) => ({ ...a, kind: 'album' as const }))} layout="grid" />
		{:else}
			<p class="text-body text-fg-2">No albums by {artist.name} in your library yet.</p>
		{/if}
	</section>
{:catch}
	<EmptyState icon="person" title="This artist didn't load" body="They may have been removed from the library, or the server can't be reached.">
		{#snippet action()}<button type="button" class="btn btn-secondary" onclick={() => attempt++}><Icon name="refresh" size={20} />Try again</button>{/snippet}
	</EmptyState>
{/await}
