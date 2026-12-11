<script lang="ts">
	// Album: palette-lit hero (play, shuffle, radio, share, more), numbered songs with disc headers,
	// release line, and more albums by the artist.
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { radio } from '$lib/discovery';
	import { playback } from '$lib/playback.svelte';
	import { totalDuration } from '$lib/playlists';
	import { share } from '$lib/social';
	import { toast, toastError } from '$lib/toast.svelte';
	import type { Album, Artist, Track } from '$lib/types';
	import { addToPlaylist } from '$lib/ui.svelte';
	import Avatar from '$lib/components/Avatar.svelte';
	import Cover from '$lib/components/Cover.svelte';
	import EmptyState from '$lib/components/EmptyState.svelte';
	import Hero from '$lib/components/Hero.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Menu from '$lib/components/Menu.svelte';
	import Shelf from '$lib/components/Shelf.svelte';
	import Skeleton from '$lib/components/Skeleton.svelte';
	import Tiles from '$lib/components/Tiles.svelte';
	import TrackList from '$lib/components/TrackList.svelte';

	const id = $derived(Number(page.params.id));
	let attempt = $state(0);
	const data = $derived.by(() => {
		void attempt;
		return api.album(id);
	});
	let artist = $state<{ artist: Artist; albums: Album[] } | null>(null);
	let docTitle = $state('Album');
	$effect(() => {
		artist = null;
		let live = true;
		data
			.then((d) => {
				if (live) docTitle = d.album.title;
				return api.artist(d.album.artist_id);
			})
			.then((a) => live && (artist = a))
			.catch(() => {});
		return () => {
			live = false;
		};
	});


	const href = $derived(`/album/${id}`);
	const fromHere = $derived(!!playback.current && playback.from?.href === href);
	const from = (a: Album) => ({ kind: 'album' as const, title: a.title, href: `/album/${a.id}` });

	function play(a: Album, tracks: Track[], shuffle = false) {
		if (!shuffle && fromHere) return void playback.toggle();
		void playback.playTracks(tracks, shuffle ? Math.floor(Math.random() * tracks.length) : 0, shuffle, from(a));
	}
	async function startRadio(a: Album, tracks: Track[]) {
		try {
			const more = await radio({ album: a.id }, tracks.map((t) => t.id));
			if (!more.length) return toast('No radio for this album yet');
			await playback.playTracks(more, 0, false, { kind: 'radio', title: `${a.title} radio` });
		} catch (e) {
			toastError(e);
		}
	}
	const more = $derived((artist?.albums ?? []).filter((a) => a.id !== id));
</script>

<svelte:head><title>{docTitle} · Mesic</title></svelte:head>

{#await data}
	<Skeleton kind="hero" class="pt-10" />
	<Skeleton kind="rows" count={8} class="mt-10" />
{:then { album, tracks }}
	<Hero coverId={album.cover_id} kind="Album" title={album.title} onplay={() => play(album, tracks)} onshuffle={() => play(album, tracks, true)} playing={fromHere && playback.playing}>
		{#snippet art()}<Cover id={album.cover_id} size={600} radius="none" class="h-full w-full" alt="" />{/snippet}
		{#snippet meta()}
			<a href="/artist/{album.artist_id}" class="flex items-center gap-2 font-bold text-fg hover:underline">
				{#if artist?.artist.cover_id}<Cover id={artist.artist.cover_id} size={64} radius="full" class="h-6 w-6" />{:else}<Avatar name={album.artist} size={24} />{/if}
				{album.artist}
			</a>
			{#if album.year}<span aria-hidden="true">·</span><span>{album.year}</span>{/if}
			<span aria-hidden="true">·</span><span>{tracks.length} {tracks.length === 1 ? 'song' : 'songs'}, {totalDuration(album.duration_ms || tracks.reduce((s, t) => s + t.duration_ms, 0))}</span>
		{/snippet}
		{#snippet actions()}
			<button type="button" class="chip" onclick={() => startRadio(album, tracks)}><Icon name="radio" size={18} />Start radio</button>
			<button type="button" class="icon-btn" onclick={() => share('album', album.id)} aria-label="Share {album.title}"><Icon name="share" /></button>
			<Menu
				label="More options for {album.title}"
				title={album.title}
				items={[
					{ label: 'Add to playlist…', icon: 'playlist-add', onclick: () => addToPlaylist(tracks) },
					{ label: 'Play next', icon: 'queue-next', onclick: () => void playback.playNext(tracks) },
					{ label: 'Add to queue', icon: 'queue-music', onclick: () => void playback.enqueue(tracks) },
					{ label: 'Go to artist', icon: 'person', href: `/artist/${album.artist_id}` }
				]}
			/>
		{/snippet}
	</Hero>

	<div class="mt-6">
		<TrackList {tracks} numbered discs showAlbum={false} from={from(album)} />
	</div>
	{#if album.year || album.genre}
		<p class="mt-6 px-2 text-caption text-fg-3">
			{album.year ? `Released ${album.year}` : ''}{album.year && album.genre ? ' · ' : ''}{#if album.genre}<a href="/search?genre={encodeURIComponent(album.genre)}" class="hover:text-fg-2 hover:underline">{album.genre}</a>{/if}
		</p>
	{/if}
	{#if more.length}
		<Shelf title="More by {album.artist}" href="/artist/{album.artist_id}" class="mt-12">
			<Tiles items={more.map((a) => ({ ...a, kind: 'album' as const }))} layout="inline" />
		</Shelf>
	{/if}
{:catch}
	<EmptyState icon="album" title="This album didn't load" body="It may have been removed from the library, or the server can't be reached.">
		{#snippet action()}<button type="button" class="btn btn-secondary" onclick={() => attempt++}><Icon name="refresh" size={20} />Try again</button>{/snippet}
	</EmptyState>
{/await}
