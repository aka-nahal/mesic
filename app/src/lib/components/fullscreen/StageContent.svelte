<script lang="ts" module>
	export type StagePanel = 'none' | 'lyrics' | 'upNext';
</script>

<script lang="ts">
	// What sits on the stage: the big artwork, the title block, and the lyrics / up next panels,
	// placed by the stage geometry. It stays when the controls fade.
	import { fmtTime } from '$lib/api';
	import { nowLyrics } from '$lib/nowlyrics.svelte';
	import { playback } from '$lib/playback.svelte';
	import { place, type StageGeometry } from '$lib/visualizer/geometry';
	import Cover from '../Cover.svelte';
	import LyricsView from '../LyricsView.svelte';

	let { g, panel, artEl = $bindable() }: { g: StageGeometry; panel: StagePanel; artEl?: HTMLElement } = $props();
	const t = $derived(playback.current);
	const lyrics = $derived(nowLyrics.lyrics);
	const artSide = $derived(g.art.r - g.art.l);
	const small = $derived(g.focus || g.mode === 'phoneLandscape');
	const align = $derived(g.centered ? 'items-center text-center' : 'items-start text-left');
	const artistLine = $derived(
		!t ? '' : g.focus && !g.phone ? t.artist : [t.artist, !g.phone || g.mode === 'phoneLandscape' ? t.album : null].filter(Boolean).join(' · ')
	);
	const next = (max: number) =>
		playback.q.items.slice(playback.q.index + 1, playback.q.index + 1 + max).map((it, k) => ({ it, i: playback.q.index + 1 + k }));
</script>

{#snippet upNext(max: number, large: boolean)}
	<div class="flex h-full flex-col justify-center">
		<p class="mb-3 pl-2 text-overline text-fg/60 uppercase">Up next</p>
		{#each next(max) as { it, i } (it.key)}
			<button type="button" class="press flex items-center gap-4 rounded-md p-2 text-left transition-colors hover:bg-fg/7" onclick={() => playback.jump(i)} aria-label="Play {it.track.title}">
				<Cover id={it.track.cover_id} size={128} radius="art-sm" class="shrink-0 {large ? 'h-16 w-16' : 'h-[52px] w-[52px]'}" />
				<span class="min-w-0 flex-1">
					<span class="block truncate font-bold tracking-[-0.3px] {large ? 'text-[19px]' : 'text-[15px]'}">{it.track.title}</span>
					<span class="mt-0.5 block truncate text-body text-fg/62">{it.track.artist}</span>
				</span>
				{#if large}<span class="numeric text-fg/50">{fmtTime(it.track.duration_ms)}</span>{/if}
			</button>
		{:else}
			<p class="p-2 text-body text-fg/60">Nothing after this song. Autoplay keeps the music going when it's on.</p>
		{/each}
	</div>
{/snippet}

<div class="pointer-events-none absolute inset-0">
	<!-- artwork: a tap plays or pauses -->
	<div class="pointer-events-auto absolute" style={place(g.art)} bind:this={artEl} data-stage-art>
		<button
			type="button"
			class="art block h-full w-full {playback.playing || !t ? '' : 'paused'}"
			onclick={() => t && playback.toggle()}
			aria-label={t ? `Artwork for ${t.title}. ${playback.playing ? 'Pause' : 'Play'}` : 'Nothing playing'}
		>
			{#key t?.cover_id ?? t?.album_id ?? 0}
				<span class="art-in block h-full w-full">
					<Cover id={t?.cover_id} size={artSide > 300 ? 1024 : 512} radius={artSide < 140 ? 'art' : 'art-hero'} class="h-full w-full shadow-art" alt="" />
				</span>
			{/key}
		</button>
	</div>

	<!-- title, artist, album -->
	<div class="meta absolute flex flex-col {align} {g.focus && g.mode !== 'phoneLandscape' ? 'justify-center' : 'justify-start'}" style={place(g.meta)} data-stage-meta>
		{#key t?.id}
			<h2
				class="title-in w-full font-extrabold text-fg {small && g.phone ? 'line-clamp-1' : 'line-clamp-2'}"
				style="font-size: {g.titleSize}px; line-height: 1.08; letter-spacing: {-g.titleSize * 0.025}px"
				title={t?.title}
			>
				{t?.title ?? 'Nothing playing'}
			</h2>
		{/key}
		{#if t}
			<p class="w-full truncate font-semibold text-fg/72 {small ? 'mt-0.5' : 'mt-1.5'}" style="font-size: {g.artistSize}px; line-height: 1.3">{artistLine}</p>
			{#if g.focus && !g.phone}
				<p class="mt-0.5 line-clamp-2 w-full text-body-sm text-fg/55">{[t.album, t.year].filter(Boolean).join(' · ')}</p>
			{/if}
		{/if}
	</div>

	{#if g.side && t && panel !== 'none'}
		<div class="side pointer-events-auto absolute" style={place(g.side)}>
			{#if panel === 'lyrics' && lyrics}
				{#key t.id}
					<LyricsView
						{lyrics}
						positionMs={playback.positionMs}
						size="stage"
						onseek={(ms) => playback.seek(ms)}
						class="stage-lyrics h-full {g.focus && !g.phone ? 'centered' : ''} {g.phone ? 'px-4' : 'px-2'}"
					/>
				{/key}
			{:else}
				{@render upNext(g.focus ? 8 : 4, !g.phone)}
			{/if}
		</div>
	{/if}
	{#if g.side2 && t}
		<div class="side pointer-events-auto absolute" style={place(g.side2)}>{@render upNext(6, true)}</div>
	{/if}
</div>

<style>
	.meta,
	.side {
		text-shadow: 0 0 18px rgb(0 0 0 / 0.45);
	}
	.art {
		transition: transform var(--dur-slow) var(--ease-soft);
	}
	.art.paused {
		transform: scale(0.94);
	}
	.art-in {
		animation: art-in var(--dur-slow) var(--ease-emphasized);
	}
	.title-in {
		animation: m-fade-in var(--dur-medium) ease-out;
	}
	@keyframes art-in {
		from {
			opacity: 0;
			transform: scale(0.97);
		}
	}
	.side :global(.stage-lyrics) {
		mask-image: linear-gradient(180deg, transparent 0, #000 12%, #000 82%, transparent 100%);
	}
	/* The stage names no source (Now Playing does). */
	.side :global(.stage-lyrics > p:last-child) {
		display: none;
	}
	.side :global(.stage-lyrics.centered .line) {
		text-align: center;
		width: 100%;
	}
	@media (prefers-reduced-motion: reduce) {
		.art,
		.art.paused {
			transition: none;
			transform: none;
		}
		.art-in {
			animation: m-fade-in var(--dur-fast);
		}
	}
</style>
