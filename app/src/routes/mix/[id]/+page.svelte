<script lang="ts">
	import { page } from '$app/state';
	import { fmtTime } from '$lib/api';
	import { mix } from '$lib/discovery';
	import { playback } from '$lib/playback.svelte';
	import { ui } from '$lib/ui.svelte';
	import Mosaic from '$lib/components/Mosaic.svelte';
	import TrackList from '$lib/components/TrackList.svelte';
	import DownloadButton from '$lib/components/DownloadButton.svelte';
	import { isTauri } from '$lib/platform';

	const id = $derived(page.params.id ?? '');
</script>

{#await mix(id)}
	<p class="mt-4 text-neutral-400">Loading…</p>
{:then m}
	{#if m}
		<div class="my-4 flex flex-col items-center gap-2 text-center">
			<Mosaic ids={m.cover_ids} size={600} class="aspect-square w-60 shadow-xl" />
			<h1 class="text-2xl font-bold">{m.title}</h1>
			<p class="max-w-sm text-sm text-neutral-300">{m.description}</p>
			<p class="text-xs text-neutral-400">Made for you · {m.tracks.length} songs · {fmtTime(m.tracks.reduce((s, t) => s + t.duration_ms, 0))}</p>
			<div class="flex flex-wrap justify-center gap-2">
				<button onclick={() => playback.playTracks(m.tracks)} class="rounded-full bg-lime-400 px-6 py-2 font-semibold text-black">Play</button>
				<button onclick={() => playback.playTracks(m.tracks, 0, true)} class="rounded-full bg-neutral-800 px-6 py-2">Shuffle</button>
				{#if isTauri}
					<button onclick={() => (ui.startGroup = { trackIds: m.tracks.map((t) => t.id), title: m.title })} class="rounded-full bg-neutral-800 px-4 py-2">Group session</button>
					<DownloadButton tracks={m.tracks} />
				{/if}
			</div>
		</div>
		<TrackList tracks={m.tracks} />
	{:else}
		<p class="mt-4 text-neutral-400">This mix isn't available.</p>
	{/if}
{:catch e}
	<p class="mt-4 text-red-400" role="alert">{e}</p>
{/await}
