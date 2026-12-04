<script lang="ts">
	import { api } from '$lib/api';
	import type { SearchResults } from '$lib/types';
	import Tiles from '$lib/components/Tiles.svelte';
	import TrackList from '$lib/components/TrackList.svelte';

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

<input bind:value={q} oninput={input} type="search" placeholder="Songs, artists, albums, playlists" aria-label="Search" class="my-4 w-full rounded-full bg-neutral-900 px-4 py-2" />

{#if res}
	{#if res.top}
		<h2 class="mb-2 font-semibold">Top result</h2>
		<Tiles items={[res.top]} />
	{/if}
	{#if res.tracks.length}<h2 class="mt-4 font-semibold">Songs</h2><TrackList tracks={res.tracks} />{/if}
	{#if res.artists.length}<h2 class="mt-4 mb-2 font-semibold">Artists</h2><Tiles items={res.artists.map((x) => ({ ...x, kind: 'artist' as const }))} />{/if}
	{#if res.albums.length}<h2 class="mt-4 mb-2 font-semibold">Albums</h2><Tiles items={res.albums.map((x) => ({ ...x, kind: 'album' as const }))} />{/if}
	{#if res.playlists.length}<h2 class="mt-4 mb-2 font-semibold">Playlists</h2><Tiles items={res.playlists.map((x) => ({ ...x, kind: 'playlist' as const }))} />{/if}
{:else if recent.length}
	<h2 class="mb-2 font-semibold">Recent searches</h2>
	{#each recent as r (r)}
		<button class="block py-2 text-neutral-300" onclick={() => { q = r; input(); }}>{r}</button>
	{/each}
{/if}
