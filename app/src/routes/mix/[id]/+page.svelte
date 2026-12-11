<script lang="ts">
	// A mix "made for you": mosaic hero with its description, play and shuffle, its songs.
	import { page } from '$app/state';
	import { mix } from '$lib/discovery';
	import { playback } from '$lib/playback.svelte';
	import { totalDuration } from '$lib/playlists';
	import type { Mix } from '$lib/types';
	import { addToPlaylist } from '$lib/ui.svelte';
	import EmptyState from '$lib/components/EmptyState.svelte';
	import Hero from '$lib/components/Hero.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Menu from '$lib/components/Menu.svelte';
	import Mosaic from '$lib/components/Mosaic.svelte';
	import Skeleton from '$lib/components/Skeleton.svelte';
	import TrackList from '$lib/components/TrackList.svelte';

	const id = $derived(page.params.id ?? '');
	let attempt = $state(0);
	const data = $derived.by(() => {
		void attempt;
		return mix(id);
	});
	let docTitle = $state('Mix');
	$effect(() => {
		data.then((m) => m && (docTitle = m.title)).catch(() => {});
	});

	const href = $derived(`/mix/${encodeURIComponent(id)}`);
	const fromHere = $derived(!!playback.current && playback.from?.href === href);
	const from = (m: Mix) => ({ kind: 'mix' as const, title: m.title, href });
	function play(m: Mix, shuffle = false) {
		if (!shuffle && fromHere) return void playback.toggle();
		void playback.playTracks(m.tracks, shuffle ? Math.floor(Math.random() * m.tracks.length) : 0, shuffle, from(m));
	}
</script>

<svelte:head><title>{docTitle} · Mesic</title></svelte:head>

{#await data}
	<Skeleton kind="hero" class="pt-10" />
	<Skeleton kind="rows" count={8} class="mt-10" />
{:then m}
	{#if m}
		<Hero coverId={m.cover_ids[0]} kind="Made for you" title={m.title} onplay={() => play(m)} onshuffle={() => play(m, true)} playing={fromHere && playback.playing}>
			{#snippet art()}<Mosaic ids={m.cover_ids} size={600} radius="none" class="h-full w-full" />{/snippet}
			{#snippet description()}
				{#if m.description}<p class="line-clamp-2 max-w-2xl text-body text-fg-2">{m.description}</p>{/if}
			{/snippet}
			{#snippet meta()}
				<span>{m.tracks.length} {m.tracks.length === 1 ? 'song' : 'songs'}</span>
				<span aria-hidden="true">·</span>
				<span>{totalDuration(m.tracks.reduce((s, t) => s + t.duration_ms, 0))}</span>
			{/snippet}
			{#snippet actions()}
				<Menu
					label="More options for {m.title}"
					title={m.title}
					items={[
						{ label: 'Add to playlist…', icon: 'playlist-add', onclick: () => addToPlaylist(m.tracks) },
						{ label: 'Play next', icon: 'queue-next', onclick: () => void playback.playNext(m.tracks) },
						{ label: 'Add to queue', icon: 'queue-music', onclick: () => void playback.enqueue(m.tracks) }
					]}
				/>
			{/snippet}
		</Hero>
		<div class="mt-6">
			<TrackList tracks={m.tracks} from={from(m)} />
		</div>
	{:else}
		<EmptyState icon="sparkle" title="This mix isn't available" body="Mixes change as you listen. Find today's on Home.">
			{#snippet action()}<a href="/" class="btn btn-secondary"><Icon name="home" size={20} />Go to Home</a>{/snippet}
		</EmptyState>
	{/if}
{:catch}
	<EmptyState icon="error" title="This mix didn't load" body="Check your connection to the server and try again.">
		{#snippet action()}<button type="button" class="btn btn-secondary" onclick={() => attempt++}><Icon name="refresh" size={20} />Try again</button>{/snippet}
	</EmptyState>
{/await}
