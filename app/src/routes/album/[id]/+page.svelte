<script lang="ts">
	import { page } from '$app/state';
	import { api, fmtTime } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import Cover from '$lib/components/Cover.svelte';
	import TrackList from '$lib/components/TrackList.svelte';
	import DownloadButton from '$lib/components/DownloadButton.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import { radio } from '$lib/discovery';
	import { share } from '$lib/social';
	import { toast } from '$lib/toast.svelte';
	import { ui } from '$lib/ui.svelte';
	import type { Album, Track } from '$lib/types';
	import { isTauri } from '$lib/platform';

	async function startRadio(album: Album, tracks: Track[]) {
		const more = await radio({ album: album.id }, tracks.map((t) => t.id));
		if (!more.length) return toast('No radio for this album yet');
		await playback.playTracks(more);
	}
</script>

{#await api.album(Number(page.params.id)) then { album, tracks }}
	<div class="mt-6 mb-8 flex flex-col items-center gap-6 text-center md:flex-row md:items-end md:text-left">
		<Cover id={album.cover_id} size={600} class="aspect-square w-56 shrink-0 rounded-[28px] shadow-pink-lg md:w-64" />
		<div class="flex min-w-0 flex-col items-center gap-2 md:items-start">
			<p class="text-xs font-bold tracking-[0.16em] text-pink-text uppercase">Album</p>
			<h1 class="h-display text-4xl lg:text-5xl">{album.title}</h1>
			<a href="/artist/{album.artist_id}" class="font-bold text-pink-text hover:text-sea">{album.artist}</a>
			<p class="text-xs text-muted">{album.year ?? ''} · {album.track_count} songs · {fmtTime(album.duration_ms)}</p>
			<div class="flex gap-2">
				<button onclick={() => playback.playTracks(tracks)} class="rounded-full bg-primary px-7 py-2.5 font-bold shadow-pink text-white transition-colors hover:bg-sea">Play</button>
				<button onclick={() => playback.playTracks(tracks, Math.floor(Math.random() * tracks.length), true)} class="rounded-full bg-mist px-7 py-2.5 font-bold text-pink-text transition-colors hover:bg-tint">Shuffle</button>
				{#if isTauri}<DownloadButton {tracks} />{/if}
			</div>
			<div class="flex gap-2 text-sm">
				<button onclick={() => startRadio(album, tracks)} class="flex items-center gap-1 rounded-full bg-mist px-3 py-1.5 font-semibold text-pink-text transition-colors hover:bg-tint"><Icon name="radio" size={16} />Radio</button>
				{#if isTauri}<button onclick={() => (ui.startGroup = { trackIds: tracks.map((t) => t.id), title: album.title })} class="flex items-center gap-1 rounded-full bg-mist px-3 py-1.5 font-semibold text-pink-text transition-colors hover:bg-tint"><Icon name="group" size={16} />Group session</button>{/if}
				<button onclick={() => share('album', album.id)} class="flex items-center gap-1 rounded-full bg-mist px-3 py-1.5 font-semibold text-pink-text transition-colors hover:bg-tint"><Icon name="share" size={16} />Share</button>
			</div>
		</div>
	</div>
	<TrackList {tracks} />
{:catch e}
	<p class="mt-4 text-bad" role="alert">{e}</p>
{/await}
