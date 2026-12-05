<script lang="ts">
	import { api } from '$lib/api';
	import type { SearchResults } from '$lib/types';
	import Tiles from '$lib/components/Tiles.svelte';
	import TrackList from '$lib/components/TrackList.svelte';
	import Icon from '$lib/components/Icon.svelte';

	let q = $state('');
	let res = $state<SearchResults | null>(null);
	let recent = $state<string[]>([]);
	let timer: ReturnType<typeof setTimeout>;
	let seq = 0;

	api.recentSearches().then((r) => (recent = r)).catch(() => {});

	function input() {
		clearTimeout(timer);
		const term = q.trim();
		if (!term) return (res = null);
		timer = setTimeout(async () => {
			const n = ++seq;
			const r = await api.search(term).catch(() => null);
			if (n === seq) res = r; // drop stale responses
		}, 200);
	}
</script>

<h1 class="h-display mt-6 mb-4 text-4xl lg:text-5xl">Search</h1>
<div class="relative mb-6">
	<Icon name="search" size={22} class="pointer-events-none absolute top-1/2 left-4 -translate-y-1/2 text-pink-text" />
	<input id="search-input" bind:value={q} oninput={input} type="search" placeholder="Songs, artists, albums, playlists" aria-label="Search" class="w-full rounded-full bg-white py-3 pr-4 pl-12 text-base shadow-pink" />
</div>

{#if res}
	{#if res.top}
		<h2 class="mb-2 text-xl font-extrabold tracking-tight">Top result</h2>
		<Tiles items={[res.top]} />
	{/if}
	{#if res.tracks.length}<h2 class="mt-6 mb-2 text-xl font-extrabold tracking-tight">Songs</h2><TrackList tracks={res.tracks} />{/if}
	{#if res.artists.length}<h2 class="mt-6 mb-2 text-xl font-extrabold tracking-tight">Artists</h2><Tiles items={res.artists.map((x) => ({ ...x, kind: 'artist' as const }))} />{/if}
	{#if res.albums.length}<h2 class="mt-6 mb-2 text-xl font-extrabold tracking-tight">Albums</h2><Tiles items={res.albums.map((x) => ({ ...x, kind: 'album' as const }))} />{/if}
	{#if res.playlists.length}<h2 class="mt-6 mb-2 text-xl font-extrabold tracking-tight">Playlists</h2><Tiles items={res.playlists.map((x) => ({ ...x, kind: 'playlist' as const }))} />{/if}
{:else if recent.length}
	<h2 class="mb-3 text-xl font-extrabold tracking-tight">Recent searches</h2>
	<div class="flex flex-wrap gap-2">
		{#each recent as r (r)}
			<button class="rounded-full bg-white px-4 py-2 text-sm font-semibold text-pink-text shadow-pink transition-colors hover:bg-mist hover:text-sea" onclick={() => { q = r; input(); }}>{r}</button>
		{/each}
	</div>
{/if}
