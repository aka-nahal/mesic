<script lang="ts">
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import Cover from '$lib/components/Cover.svelte';
	import Tiles from '$lib/components/Tiles.svelte';
</script>

{#await api.artist(Number(page.params.id)) then { artist, albums }}
	<div class="my-4 flex flex-col items-center gap-2">
		<Cover id={artist.cover_id} size={600} class="aspect-square w-48 rounded-full" />
		<h1 class="text-2xl font-bold">{artist.name}</h1>
	</div>
	<h2 class="mb-2 font-semibold">Albums</h2>
	<Tiles items={albums.map((a) => ({ ...a, kind: 'album' as const }))} />
{:catch e}
	<p class="mt-4 text-red-400" role="alert">{e}</p>
{/await}
