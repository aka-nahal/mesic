<script lang="ts">
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import Cover from '$lib/components/Cover.svelte';
	import Tiles from '$lib/components/Tiles.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import { radio } from '$lib/discovery';
	import { playback } from '$lib/playback.svelte';
	import { toast } from '$lib/toast.svelte';

	async function startRadio(id: number) {
		const tracks = await radio({ artist: id });
		if (!tracks.length) return toast('No radio for this artist yet');
		await playback.playTracks(tracks);
	}
</script>

{#await api.artist(Number(page.params.id)) then { artist, albums }}
	<div class="my-4 flex flex-col items-center gap-2">
		<Cover id={artist.cover_id} size={600} class="aspect-square w-48 rounded-full" />
		<h1 class="text-2xl font-bold">{artist.name}</h1>
		<button onclick={() => startRadio(artist.id)} class="flex items-center gap-1 rounded-full bg-lime-400 px-5 py-2 font-semibold text-black"><Icon name="radio" size={18} />Start radio</button>
	</div>
	<h2 class="mb-2 font-semibold">Albums</h2>
	<Tiles items={albums.map((a) => ({ ...a, kind: 'album' as const }))} />
{:catch e}
	<p class="mt-4 text-red-400" role="alert">{e}</p>
{/await}
