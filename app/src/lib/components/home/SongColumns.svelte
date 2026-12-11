<script lang="ts" module>
	import { radio } from '$lib/discovery';
	import { playback } from '$lib/playback.svelte';
	import { share } from '$lib/social';
	import { toast } from '$lib/toast.svelte';
	import type { Track } from '$lib/types';
	import { addToPlaylist } from '$lib/ui.svelte';
	import type { MenuItem } from '../Menu.svelte';

	async function startRadio(t: Track) {
		const more = await radio({ track: t.id }, [t.id]).catch(() => []);
		if (!more.length) return toast('No radio for this song yet');
		await playback.playTracks([t, ...more.filter((x) => x.id !== t.id)], 0, false, { kind: 'radio', title: `${t.title} radio` });
	}

	/** The song menu of Home's song rows (same entries as TrackList's). */
	export const songMenu = (t: Track): MenuItem[] => [
		{ label: 'Play next', icon: 'queue-next', onclick: () => void playback.playNext([t]) },
		{ label: 'Add to queue', icon: 'queue-music', onclick: () => void playback.enqueue([t]) },
		{ label: 'Add to playlist…', icon: 'playlist-add', onclick: () => addToPlaylist([t]) },
		{ label: 'Start radio', icon: 'radio', onclick: () => void startRadio(t) },
		{ label: 'Share', icon: 'share', onclick: () => void share('track', t.id) },
		{ label: 'Go to album', icon: 'album', href: `/album/${t.album_id}` },
		{ label: 'Go to artist', icon: 'person', href: `/artist/${t.artist_id}` }
	];
</script>

<script lang="ts">
	// "Recently played" on Home: songs in columns of four compact rows that scroll sideways (three
	// columns in view on desktop).
	import { fmtTime } from '$lib/api';
	import type { PlayFrom } from '$lib/types';
	import Cover from '../Cover.svelte';
	import EqBars from '../EqBars.svelte';
	import Menu from '../Menu.svelte';

	let { tracks, from }: { tracks: Track[]; from: PlayFrom } = $props();
	const columns = $derived(Array.from({ length: Math.ceil(tracks.length / 4) }, (_, c) => tracks.slice(c * 4, c * 4 + 4).map((t, r) => ({ t, i: c * 4 + r }))));

	function play(i: number) {
		const t = tracks[i];
		if (playback.current?.id === t.id) return void playback.toggle();
		void playback.playTracks(tracks, i, false, from);
	}
</script>

{#each columns as col, c (c)}
	<ul class="col flex shrink-0 flex-col gap-1">
		{#each col as { t, i } (i)}
			{@const cur = playback.current?.id === t.id}
			<li class="group flex h-14 items-center gap-1 rounded-sm pr-1 transition-colors hover:bg-fg/6 focus-within:bg-fg/6">
				<button type="button" class="flex h-full min-w-0 flex-1 items-center gap-3 rounded-sm pl-1.5 text-left" onclick={() => play(i)} aria-label="Play {t.title}" aria-current={cur ? 'true' : undefined}>
					<span class="relative shrink-0">
						<Cover id={t.cover_id} size={96} radius="art-sm" class="h-11 w-11" />
						{#if cur}<span class="absolute inset-0 grid place-items-center rounded-art-sm bg-black/45"><EqBars playing={playback.playing} /></span>{/if}
					</span>
					<span class="min-w-0 flex-1">
						<span class="block truncate text-body-strong {cur ? 'text-accent-strong' : ''}">{t.title}</span>
						<span class="block truncate text-body-sm text-fg-2">{t.artist}</span>
					</span>
				</button>
				<span class="numeric hidden w-10 shrink-0 text-right sm:block">{fmtTime(t.duration_ms)}</span>
				<Menu items={songMenu(t)} label="More options for {t.title}" title={t.title} triggerClass="icon-btn icon-btn-sm" size={20} />
			</li>
		{/each}
	</ul>
{/each}

<style>
	.col {
		width: min(86vw, 420px);
	}
	@media (min-width: 900px) {
		.col {
			/* Three columns in the shelf (an inline-size container), the next peeking in. */
			width: calc((100cqw - 32px) / 3.15);
			min-width: 280px;
		}
	}
</style>
