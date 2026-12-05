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
	<p class="mt-4 text-muted">Loading…</p>
{:then m}
	{#if m}
		<div class="mt-6 mb-8 flex flex-col items-center gap-6 text-center md:flex-row md:items-end md:text-left">
			<Mosaic ids={m.cover_ids} size={600} class="aspect-square w-56 shrink-0 rounded-[28px] shadow-pink-lg md:w-64" />
			<div class="flex min-w-0 flex-col items-center gap-2 md:items-start">
				<p class="text-xs font-bold tracking-[0.16em] text-pink-text uppercase">Made for you</p>
				<h1 class="h-display text-4xl lg:text-5xl">{m.title}</h1>
				<p class="max-w-sm text-sm text-muted">{m.description}</p>
				<p class="text-xs text-muted">Made for you · {m.tracks.length} songs · {fmtTime(m.tracks.reduce((s, t) => s + t.duration_ms, 0))}</p>
				<div class="flex flex-wrap justify-center gap-2 md:justify-start">
					<button onclick={() => playback.playTracks(m.tracks)} class="rounded-full bg-primary px-7 py-2.5 font-bold shadow-pink text-white transition-colors hover:bg-sea">Play</button>
					<button onclick={() => playback.playTracks(m.tracks, 0, true)} class="rounded-full bg-mist px-7 py-2.5 font-bold text-pink-text transition-colors hover:bg-tint">Shuffle</button>
					{#if isTauri}
						<button onclick={() => (ui.startGroup = { trackIds: m.tracks.map((t) => t.id), title: m.title })} class="rounded-full bg-mist px-4 py-2 font-semibold text-pink-text transition-colors hover:bg-tint">Group session</button>
						<DownloadButton tracks={m.tracks} />
					{/if}
				</div>
			</div>
		</div>
		<TrackList tracks={m.tracks} />
	{:else}
		<p class="mt-4 text-muted">This mix isn't available.</p>
	{/if}
{:catch e}
	<p class="mt-4 text-bad" role="alert">{e}</p>
{/await}
