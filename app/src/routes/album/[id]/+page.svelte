<script lang="ts">
	import { page } from '$app/state';
	import { api, fmtTime } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import Cover from '$lib/components/Cover.svelte';
	import TrackList from '$lib/components/TrackList.svelte';
	import DownloadButton from '$lib/components/DownloadButton.svelte';
</script>

{#await api.album(Number(page.params.id)) then { album, tracks }}
	<div class="my-4 flex flex-col items-center gap-2 text-center">
		<Cover id={album.cover_id} size={600} class="aspect-square w-60" />
		<h1 class="text-2xl font-bold">{album.title}</h1>
		<a href="/artist/{album.artist_id}" class="text-neutral-300">{album.artist}</a>
		<p class="text-xs text-neutral-400">{album.year ?? ''} · {album.track_count} songs · {fmtTime(album.duration_ms)}</p>
		<div class="flex gap-2">
			<button onclick={() => playback.playTracks(tracks)} class="rounded-full bg-lime-400 px-6 py-2 font-semibold text-black">Play</button>
			<button onclick={() => playback.playTracks(tracks, Math.floor(Math.random() * tracks.length), true)} class="rounded-full bg-neutral-800 px-6 py-2">Shuffle</button>
			<DownloadButton {tracks} />
		</div>
	</div>
	<TrackList {tracks} />
{:catch e}
	<p class="mt-4 text-red-400" role="alert">{e}</p>
{/await}
