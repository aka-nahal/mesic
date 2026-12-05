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
	<div class="mt-6 mb-8 flex flex-col items-center gap-6 text-center md:flex-row md:items-end md:text-left">
		<Cover id={artist.cover_id} size={600} class="aspect-square w-48 shrink-0 rounded-full shadow-pink-lg md:w-56" />
		<div class="flex min-w-0 flex-col items-center gap-2 md:items-start">
			<p class="text-xs font-bold tracking-[0.16em] text-pink-text uppercase">Artist</p>
			<h1 class="h-display text-4xl lg:text-5xl">{artist.name}</h1>
			<button onclick={() => startRadio(artist.id)} class="flex items-center gap-1 rounded-full bg-primary px-5 py-2 font-semibold text-white transition-colors hover:bg-sea"><Icon name="radio" size={18} />Start radio</button>
		</div>
	</div>
	<h2 class="mb-2 text-xl font-extrabold tracking-tight">Albums</h2>
	<Tiles items={albums.map((a) => ({ ...a, kind: 'album' as const }))} />
{:catch e}
	<p class="mt-4 text-bad" role="alert">{e}</p>
{/await}
