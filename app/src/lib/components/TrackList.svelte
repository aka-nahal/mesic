<script lang="ts">
	// Song rows: number (or art), title and artist, album column on wide screens, like, duration and
	// a more menu. The current song shows in accent with an equalizer. `discs` adds "Disc 2" headers.
	import { fmtTime } from '$lib/api';
	import { radio } from '$lib/discovery';
	import { playback } from '$lib/playback.svelte';
	import { share } from '$lib/social';
	import { isLiked, toggleLike } from '$lib/likes.svelte';
	import { toast } from '$lib/toast.svelte';
	import type { PlayFrom, Track } from '$lib/types';
	import { addToPlaylist } from '$lib/ui.svelte';
	import Cover from './Cover.svelte';
	import EqBars from './EqBars.svelte';
	import Icon from './Icon.svelte';
	import Menu, { type MenuItem } from './Menu.svelte';

	let {
		tracks,
		onremove,
		recommended,
		numbered = false,
		showAlbum = true,
		discs = false,
		from = null
	}: {
		tracks: Track[];
		onremove?: (position: number) => void;
		recommended?: boolean[];
		/** Track numbers instead of artwork (albums). */
		numbered?: boolean;
		/** Album in the second line and the album column (off on album pages). */
		showAlbum?: boolean;
		/** "Disc N" headers when the tracks span more than one disc. */
		discs?: boolean;
		/** Play context passed to playTracks ("PLAYING FROM ..."). */
		from?: PlayFrom | null;
	} = $props();

	const multiDisc = $derived(discs && new Set(tracks.map((t) => t.disc_no ?? 1)).size > 1);

	const like = (t: Track) => void toggleLike(t);
	async function startRadio(t: Track) {
		const more = await radio({ track: t.id }, [t.id]).catch(() => []);
		if (!more.length) return toast('No radio for this song yet');
		await playback.playTracks([t, ...more.filter((x) => x.id !== t.id)], 0, false, { kind: 'radio', title: `${t.title} radio` });
	}
	function play(i: number) {
		const t = tracks[i];
		if (playback.current?.id === t.id && playback.q.index >= 0 && !playback.playing) return void playback.toggle();
		void playback.playTracks(tracks, i, false, from);
	}
	const items = (t: Track, i: number): MenuItem[] => [
		{ label: 'Play next', icon: 'queue-next', onclick: () => void playback.playNext([t]) },
		{ label: 'Add to queue', icon: 'queue-music', onclick: () => void playback.enqueue([t]) },
		{ label: 'Add to playlist…', icon: 'playlist-add', onclick: () => addToPlaylist([t]) },
		{ label: 'Start radio', icon: 'radio', onclick: () => void startRadio(t) },
		{ label: 'Share', icon: 'share', onclick: () => void share('track', t.id) },
		{ label: 'Go to album', icon: 'album', href: `/album/${t.album_id}` },
		{ label: 'Go to artist', icon: 'person', href: `/artist/${t.artist_id}` },
		...(onremove ? [{ label: 'Remove from playlist', icon: 'delete' as const, onclick: () => onremove(i) }] : [])
	];
</script>

<ul class="flex flex-col">
	{#each tracks as t, i (t.id + ':' + i)}
		{@const cur = playback.current?.id === t.id}
		{#if multiDisc && (i === 0 || (tracks[i - 1].disc_no ?? 1) !== (t.disc_no ?? 1))}
			<li class="eyebrow px-2 pt-5 pb-2" aria-hidden="true">Disc {t.disc_no ?? 1}</li>
		{/if}
		<li class="group row flex h-14 items-center gap-1 rounded-sm pr-1 transition-colors hover:bg-fg/6 focus-within:bg-fg/6">
			<button type="button" class="flex h-full min-w-0 flex-1 items-center gap-3 rounded-sm pl-2 text-left" onclick={() => play(i)} aria-label="Play {t.title}" aria-current={cur ? 'true' : undefined}>
				{#if numbered}
					<span class="grid w-7 shrink-0 place-items-center text-[15px] font-semibold text-fg-3 tabular-nums">
						{#if cur}<EqBars playing={playback.playing} />{:else}<span class="group-hover:hidden">{t.track_no ?? i + 1}</span><Icon name="play" size={20} class="hidden text-fg group-hover:block" />{/if}
					</span>
				{:else}
					<span class="relative shrink-0">
						<Cover id={t.cover_id} size={96} radius="art-sm" class="h-11 w-11" />
						{#if cur}<span class="absolute inset-0 grid place-items-center rounded-art-sm bg-black/45"><EqBars playing={playback.playing} /></span>{/if}
					</span>
				{/if}
				<span class="min-w-0 flex-1">
					<span class="block truncate text-body-strong {cur ? 'text-accent-strong' : ''}">{t.title}</span>
					<span class="flex min-w-0 items-center gap-1.5 text-body-sm text-fg-2">
						{#if recommended?.[i]}<span class="tag text-accent-strong" title="Recommended by smart shuffle">Rec</span>{/if}
						<span class="truncate">{t.artist}{showAlbum ? ` · ${t.album}` : ''}</span>
					</span>
				</span>
			</button>
			{#if showAlbum}
				<a href="/album/{t.album_id}" class="album-col hidden w-[28%] min-w-0 truncate text-body-sm text-fg-2 hover:text-fg hover:underline">{t.album}</a>
			{/if}
			<button
				type="button"
				onclick={() => like(t)}
				aria-label={isLiked(t) ? `Unlike ${t.title}` : `Like ${t.title}`}
				aria-pressed={isLiked(t)}
				class="icon-btn icon-btn-sm after:hidden {isLiked(t) ? 'text-accent-strong' : 'opacity-0 group-hover:opacity-100 group-focus-within:opacity-100 pointer-coarse:opacity-100'}"
			><Icon name={isLiked(t) ? 'heart-fill' : 'heart'} size={20} /></button>
			<span class="numeric w-11 shrink-0 text-right">{fmtTime(t.duration_ms)}</span>
			<Menu items={items(t, i)} label="More options for {t.title}" title={t.title} triggerClass="icon-btn icon-btn-sm" size={20} />
		</li>
	{/each}
</ul>

<style>
	@media (min-width: 1100px) {
		.album-col {
			display: block;
		}
	}
</style>
