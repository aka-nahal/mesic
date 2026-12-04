<script lang="ts">
	import { page } from '$app/state';
	import { api, fmtTime } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import Cover from '$lib/components/Cover.svelte';
	import TrackList from '$lib/components/TrackList.svelte';
	import DownloadButton from '$lib/components/DownloadButton.svelte';

	const id = $derived(Number(page.params.id));
	let reload = $state(0);
	const remove = (position: number) => api.playlistRemove(id, [position]).then(() => reload++);
</script>

{#key reload}
	{#await api.playlist(id) then { playlist, tracks }}
		<div class="my-4 flex flex-col items-center gap-2 text-center">
			<Cover id={playlist.cover_id} size={600} class="aspect-square w-60" />
			<h1 class="text-2xl font-bold">{playlist.name}</h1>
			<p class="text-xs text-neutral-400">{playlist.owner} · {playlist.track_count} songs · {fmtTime(playlist.duration_ms)}</p>
			<div class="flex gap-2">
				<button onclick={() => playback.playTracks(tracks)} class="rounded-full bg-lime-400 px-6 py-2 font-semibold text-black">Play</button>
				<button onclick={() => playback.playTracks(tracks, Math.floor(Math.random() * tracks.length), true)} class="rounded-full bg-neutral-800 px-6 py-2">Shuffle</button>
				<DownloadButton {tracks} />
			</div>
		</div>
		<TrackList {tracks} onremove={remove} />
	{:catch e}
		<p class="mt-4 text-red-400" role="alert">{e}</p>
	{/await}
{/key}
