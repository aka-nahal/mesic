<script lang="ts">
	// Desktop player bar (88 px, always there when signed in): the song on the left, transport and
	// seek in the middle, quality, lyrics, queue, volume, full screen and Now Playing on the right.
	// The right cluster drops controls as it narrows (the chip's long label, the slider, lyrics, full
	// screen, then the chip's label), so nothing is ever cut.
	import { page } from '$app/state';
	import { enterFullscreen } from '$lib/fullscreen.svelte';
	import { playback } from '$lib/playback.svelte';
	import { isLiked, toggleLike } from '$lib/likes.svelte';
	import { toast } from '$lib/toast.svelte';
	import { closeSheet, openSheet, ui } from '$lib/ui.svelte';
	import { nowLyrics } from '$lib/nowlyrics.svelte';
	import Cover from './Cover.svelte';
	import Icon from './Icon.svelte';
	import QualityChip from './quality/QualityChip.svelte';
	import SeekBar from './SeekBar.svelte';

	const t = $derived(playback.current);
	const sheetOpen = $derived(!!page.state.sheet);

	// One toast per playback error (the line under the title says it too).
	let lastError = '';
	$effect(() => {
		const e = playback.error;
		if (e && e !== lastError) toast(e, 'error');
		lastError = e;
	});

	// Liked state of the playing song (shared with every other heart).
	const liked = $derived(isLiked(t));
	const like = () => t && void toggleLike(t);

	// The lyrics button is disabled for songs without lyrics.
	const hasLyrics = $derived(!!nowLyrics.lyrics);

	// Volume and mute.
	let before = 1;
	const vol = $derived(playback.volume);
	const volIcon = $derived(vol === 0 ? 'volume-off' : vol < 0.5 ? 'volume-down' : 'volume-up');
	function mute() {
		if (vol > 0) {
			before = vol;
			void playback.setVolume(0);
		} else void playback.setVolume(before || 0.6);
	}

	let cluster = $state(600);
	// Narrowing: the chip's long label goes first and the slider shrinks, then the slider, lyrics
	// and full screen go, then the chip's label. The slider stays down to 1280 px windows.
	const chipLabel = $derived(cluster < 240 ? 'none' : cluster < 400 ? 'short' : 'full');
	let mid = $state(1200);
</script>

<div class="grid h-[88px] items-center gap-4 bg-bg px-4 {mid < 1100 ? 'grid-cols-[3fr_5fr_3fr]' : 'grid-cols-[3fr_4fr_3fr]'}" bind:clientWidth={mid}>
	<!-- the song -->
	<div class="flex min-w-0 items-center gap-3">
		{#if t}
			<button type="button" class="press shrink-0 rounded-art-sm" onclick={() => (sheetOpen ? closeSheet() : openSheet())} aria-label={sheetOpen ? 'Close now playing' : 'Now playing'}>
				<Cover id={t.cover_id} size={128} radius="art-sm" class="h-14 w-14" />
			</button>
			<div class="min-w-0">
				<a href="/album/{t.album_id}" class="block truncate text-[14px] font-semibold hover:underline">{t.title}</a>
				{#if playback.error}
					<p class="truncate text-[13px] text-bad" role="alert">{playback.error}</p>
				{:else}
					<a href="/artist/{t.artist_id}" class="block truncate text-[13px] text-fg-2 hover:text-fg hover:underline">{t.artist}</a>
				{/if}
			</div>
			<button type="button" class="icon-btn icon-btn-sm after:hidden {liked ? 'text-accent-strong' : ''}" aria-pressed={liked} aria-label={liked ? 'Remove from Liked Songs' : 'Save to Liked Songs'} onclick={like}>
				<Icon name={liked ? 'heart-fill' : 'heart'} size={20} />
			</button>
		{:else}
			<span class="grid h-14 w-14 shrink-0 place-items-center rounded-art-sm bg-surface text-fg-3"><Icon name="music-note" size={24} /></span>
			<span class="text-[14px] text-fg-2">Nothing playing</span>
		{/if}
	</div>

	<!-- transport -->
	<div class="flex min-w-0 flex-col items-center gap-1">
		<div class="flex items-center gap-2">
			<button type="button" class="icon-btn icon-btn-sm" aria-label="Shuffle" aria-pressed={playback.shuffle} disabled={!t} onclick={() => playback.toggleShuffle()}><Icon name="shuffle" size={19} /></button>
			<button type="button" class="icon-btn h-[38px] w-[38px] text-fg" aria-label="Previous" disabled={!t} onclick={() => playback.prev()}><Icon name="prev" size={26} /></button>
			<button type="button" class="play-btn h-10 w-10" aria-label={playback.playing ? 'Pause' : 'Play'} disabled={!t} onclick={() => playback.toggle()}>
				<Icon name={playback.playing ? 'pause' : 'play'} size={24} />
			</button>
			<button type="button" class="icon-btn h-[38px] w-[38px] text-fg" aria-label="Next" disabled={!t} onclick={() => playback.next()}><Icon name="next" size={26} /></button>
			<button type="button" class="icon-btn icon-btn-sm" aria-label="Repeat: {playback.q.repeat === 'off' ? 'off' : playback.q.repeat === 'all' ? 'all' : 'one'}" aria-pressed={playback.q.repeat !== 'off'} disabled={!t} onclick={() => playback.cycleRepeat()}>
				<Icon name={playback.q.repeat === 'one' ? 'repeat-one' : 'repeat'} size={19} />
			</button>
		</div>
		<SeekBar pos={playback.positionMs} duration={t?.duration_ms ?? 0} onseek={(ms) => playback.seek(ms)} class="max-w-[640px]" />
	</div>

	<!-- the rest -->
	<div class="flex min-w-0 items-center justify-end gap-1" bind:clientWidth={cluster}>
		<QualityChip dense label={chipLabel} class="mr-1" />
		{#if cluster >= 320}
			<button type="button" class="icon-btn icon-btn-sm" aria-label="Lyrics" title={hasLyrics ? 'Lyrics' : 'No lyrics for this song'} disabled={!hasLyrics} aria-pressed={sheetOpen && ui.sheetTab === 'lyrics'} onclick={() => (sheetOpen && ui.sheetTab === 'lyrics' ? closeSheet() : openSheet('lyrics'))}>
				<Icon name="lyrics" size={20} />
			</button>
		{/if}
		<button type="button" class="icon-btn icon-btn-sm" aria-label="Up next" aria-pressed={sheetOpen && ui.sheetTab === 'queue'} onclick={() => (sheetOpen && ui.sheetTab === 'queue' ? closeSheet() : openSheet('queue'))}>
			<Icon name="queue" size={20} />
		</button>
		<button type="button" class="icon-btn icon-btn-sm" aria-label={vol === 0 ? 'Unmute' : 'Mute'} onclick={mute}><Icon name={volIcon} size={20} /></button>
		{#if cluster >= 335}
			<input
				type="range"
				min="0"
				max="1"
				step="0.01"
				value={vol}
				oninput={(e) => playback.setVolume(Number(e.currentTarget.value))}
				aria-label="Volume"
				aria-valuetext="{Math.round(vol * 100)} %"
				class="vol {cluster >= 360 ? 'w-24' : 'w-[72px]'}"
				style="--v: {vol * 100}%"
			/>
		{/if}
		{#if cluster >= 300}
			<button type="button" class="icon-btn icon-btn-sm" aria-label="Full screen" title="Full screen (F)" disabled={!t} onclick={() => enterFullscreen()}><Icon name="fullscreen" size={22} /></button>
		{/if}
		<button type="button" class="icon-btn icon-btn-sm" aria-label={sheetOpen ? 'Close now playing' : 'Now playing'} title={sheetOpen ? 'Close now playing (Esc)' : 'Now playing'} aria-expanded={sheetOpen} onclick={() => (sheetOpen ? closeSheet() : openSheet())}>
			<Icon name={sheetOpen ? 'collapse' : 'expand'} size={18} />
		</button>
	</div>
</div>

<style>
	.vol {
		appearance: none;
		height: 18px;
		background: transparent;
		cursor: pointer;
	}
	.vol::-webkit-slider-runnable-track {
		height: 4px;
		border-radius: 999px;
		background: linear-gradient(90deg, var(--m-fg) var(--v), color-mix(in srgb, var(--m-fg) 18%, transparent) var(--v));
	}
	.vol::-moz-range-track {
		height: 4px;
		border-radius: 999px;
		background: linear-gradient(90deg, var(--m-fg) var(--v), color-mix(in srgb, var(--m-fg) 18%, transparent) var(--v));
	}
	.vol::-webkit-slider-thumb {
		appearance: none;
		width: 12px;
		height: 12px;
		margin-top: -4px;
		border-radius: 999px;
		background: var(--m-fg);
		opacity: 0;
		transition: opacity var(--dur-fast);
	}
	.vol::-moz-range-thumb {
		width: 12px;
		height: 12px;
		border: none;
		border-radius: 999px;
		background: var(--m-fg);
		opacity: 0;
	}
	.vol:hover::-webkit-slider-thumb,
	.vol:focus-visible::-webkit-slider-thumb {
		opacity: 1;
	}
	.vol:hover::-moz-range-thumb,
	.vol:focus-visible::-moz-range-thumb {
		opacity: 1;
	}
	.vol:hover::-webkit-slider-runnable-track {
		background: linear-gradient(90deg, var(--m-accent) var(--v), color-mix(in srgb, var(--m-fg) 18%, transparent) var(--v));
	}
</style>
