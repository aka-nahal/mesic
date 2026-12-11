<script lang="ts">
	// Home: greeting, quick picks, the new-music spotlight, the server's sections in its order (song
	// columns, a monthly chart, shelves), your playlists, artists, and friend activity.
	import { api } from '$lib/api';
	import { madeForYou } from '$lib/discovery';
	import { assembleSections, quickPicks, SECTION, SECTION_OVERLINE, spotlightAlbums } from '$lib/greeting';
	import { library } from '$lib/library.svelte';
	import type { Album, Artist, HomeSection, Item, Track } from '$lib/types';
	import { ui } from '$lib/ui.svelte';
	import EmptyState from '$lib/components/EmptyState.svelte';
	import FriendActivity from '$lib/components/FriendActivity.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Shelf from '$lib/components/Shelf.svelte';
	import Skeleton from '$lib/components/Skeleton.svelte';
	import Tiles from '$lib/components/Tiles.svelte';
	import Chart from '$lib/components/home/Chart.svelte';
	import Greeting from '$lib/components/home/Greeting.svelte';
	import QuickPicks from '$lib/components/home/QuickPicks.svelte';
	import SongColumns from '$lib/components/home/SongColumns.svelte';
	import Spotlight from '$lib/components/home/Spotlight.svelte';

	interface Feed {
		sections: HomeSection[];
		newest: Album[];
		artists: Artist[];
	}

	let attempt = $state(0);
	const soft = <T,>(p: Promise<T[]>) => p.catch(() => [] as T[]);
	const feed = $derived.by(() => {
		void attempt;
		return Promise.all([api.home(), soft(madeForYou()), soft(api.albums('newest')), soft(api.artists())]).then(
			([home, mixes, newest, artists]): Feed => ({ sections: assembleSections(home, mixes), newest: newest.slice(0, 20), artists: artists.slice(0, 30) })
		);
	});

	const tracksOf = (s: HomeSection) => s.items.filter((i): i is Item & { kind: 'track' } => i.kind === 'track') as Track[];
	const onlyTracks = (s: HomeSection) => s.items.every((i) => i.kind === 'track');
</script>

<svelte:head><title>Home · Mesic</title></svelte:head>

<Greeting />

{#await feed}
	<div class="flex flex-col gap-10" aria-busy="true">
		<div class="grid grid-cols-2 gap-2 desk:grid-cols-3 wide:grid-cols-4">
			{#each { length: ui.wide ? 8 : 6 } as _, i (i)}<div class="skeleton h-16 rounded-sm"></div>{/each}
		</div>
		<div class="skeleton rounded-lg {ui.wide ? 'h-[264px]' : 'h-[196px]'}"></div>
		<Skeleton kind="shelf" />
	</div>
{:then f}
	{#if !f.sections.length && !f.newest.length}
		<EmptyState icon="library" title="Your library is empty" body="Add music to your server and it shows up here.">
			{#snippet action()}<a href="/search" class="btn btn-secondary"><Icon name="search" size={20} />Search</a>{/snippet}
		</EmptyState>
	{:else}
		{@const spotlight = spotlightAlbums(f.sections, f.newest)}
		<div class="flex flex-col {ui.wide ? 'gap-10' : 'gap-8'}">
			<QuickPicks items={quickPicks(f.sections, library.playlists, f.newest, 7)} />
			{#if spotlight.length}<Spotlight albums={spotlight} />{/if}
			{#each f.sections as s (s.id)}
				{@const from = { kind: 'home' as const, title: s.title }}
				{#if s.id === SECTION.topSongsMonth && onlyTracks(s)}
					<Chart title={s.title} overline={SECTION_OVERLINE[s.id]} tracks={tracksOf(s)} {from} />
				{:else if s.id === SECTION.recentlyPlayed && onlyTracks(s)}
					<Shelf title={s.title} overline={SECTION_OVERLINE[s.id]} class="@container">
						<SongColumns tracks={tracksOf(s)} {from} />
					</Shelf>
				{:else}
					<Shelf title={s.title} overline={SECTION_OVERLINE[s.id]}>
						<Tiles items={s.items} layout="inline" />
					</Shelf>
				{/if}
			{/each}
			{#if library.playlists.length}
				<Shelf title="Your playlists" href="/library">
					<Tiles items={library.playlists.map((p) => ({ ...p, kind: 'playlist' as const }))} layout="inline" />
				</Shelf>
			{/if}
			{#if f.artists.length}
				<Shelf title="Artists in your library" href="/library?tab=artists">
					<Tiles items={f.artists.map((a) => ({ ...a, kind: 'artist' as const }))} layout="inline" />
				</Shelf>
			{/if}
			<FriendActivity />
		</div>
	{/if}
{:catch}
	<EmptyState icon="error" title="Home didn't load" body="Check your connection to the server and try again.">
		{#snippet action()}<button type="button" class="btn btn-secondary" onclick={() => attempt++}><Icon name="refresh" size={20} />Try again</button>{/snippet}
	</EmptyState>
{/await}
