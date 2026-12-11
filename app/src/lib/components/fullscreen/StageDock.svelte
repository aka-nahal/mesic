<script lang="ts">
	// Progress and transport. Desktop: the seek bar, then one row (like and quality left, transport
	// in the middle, the stage's buttons right), dropping the least-used controls as it narrows.
	// Phones: seek bar, a big transport row, then lyrics / up next / style. Phone landscape: one
	// compact row.
	import { isLiked, toggleLike } from '$lib/likes.svelte';
	import { exitFullscreen, fullscreen, toggleStageLyrics, toggleStageUpNext } from '$lib/fullscreen.svelte';
	import { playback } from '$lib/playback.svelte';
	import { reason } from '$lib/quality';
	import { quality } from '$lib/quality.svelte';
	import type { StageGeometry } from '$lib/visualizer/geometry';
	import Icon from '../Icon.svelte';
	import QualityChip from '../quality/QualityChip.svelte';
	import SeekBar from '../SeekBar.svelte';
	import AmbientPill from './AmbientPill.svelte';
	import StageButton from './StageButton.svelte';

	let { g, hasLyrics, ambient, onstyle }: { g: StageGeometry; hasLyrics: boolean; ambient: boolean; onstyle: () => void } = $props();

	const t = $derived(playback.current);
	const has = $derived(!!t);
	const dur = $derived(t?.duration_ms ?? 0);
	const why = $derived(quality.current ? reason(quality.current) : null);

	// ---------- like (shared with every other heart) ----------
	const liked = $derived(isLiked(t));
	const like = () => t && void toggleLike(t);

	// ---------- volume ----------
	let before = 1;
	const vol = $derived(playback.volume);
	function mute() {
		if (vol > 0) {
			before = vol;
			void playback.setVolume(0);
		} else void playback.setVolume(before || 0.6);
	}

	// ---------- what fits in one row ----------
	let row = $state(1200);
	const plans = [
		{ slider: true, volume: true, extras: true },
		{ slider: false, volume: true, extras: true },
		{ slider: false, volume: false, extras: true },
		{ slider: false, volume: false, extras: false }
	];
	const CHIP = 150;
	const plan = $derived.by(() => {
		for (const p of plans) {
			const transport = p.extras ? 48 + 56 + 64 + 56 + 48 + 4 * 12 : 56 + 64 + 56 + 2 * 12;
			const right = 40 * 4 + 4 * 3 + 8 + (p.volume ? 36 : 0) + (p.slider ? 128 : 0);
			const side = (row - transport) / 2;
			if (side >= 44 + 12 + CHIP && side >= right) return p;
		}
		return plans[plans.length - 1];
	});
	const roomForPill = $derived.by(() => {
		const transport = plan.extras ? 320 : 200;
		const right = 40 * 4 + 20 + (plan.volume ? 36 : 0) + (plan.slider ? 128 : 0);
		return (row - transport) / 2 - right >= 110;
	});
	const repeatLabel = $derived(playback.q.repeat === 'off' ? 'Repeat: off' : playback.q.repeat === 'all' ? 'Repeat: all' : 'Repeat: this song');
</script>

{#snippet transport(play: number, spread: boolean, compact: boolean, extras: boolean)}
	{@const small = compact ? 40 : 48}
	{@const skip = compact ? 44 : 56}
	<div class="flex items-center {spread ? 'w-full justify-between' : 'justify-center gap-3'}">
		{#if extras}
			<button type="button" class="tbtn {playback.shuffle ? 'on' : ''}" style="--s: {small}px" aria-pressed={playback.shuffle} aria-label="Shuffle" title={playback.shuffle ? 'Shuffle: on' : 'Shuffle: off'} disabled={!has} onclick={() => playback.toggleShuffle()}><Icon name="shuffle" size={Math.round(small * 0.5)} /></button>
		{/if}
		<button type="button" class="tbtn" style="--s: {skip}px" aria-label="Previous" title="Previous" disabled={!has} onclick={() => playback.prev()}><Icon name="prev" size={Math.round(skip * 0.62)} /></button>
		<button type="button" class="play-btn play-btn-accent" style="width: {play}px; height: {play}px" aria-label={playback.playing ? 'Pause' : 'Play'} title={playback.playing ? 'Pause (Space)' : 'Play (Space)'} disabled={!has} onclick={() => playback.toggle()}>
			{#if playback.buffering && playback.playing}
				<span class="spin rounded-full border-[3px] border-current border-t-transparent" style="width: {play * 0.4}px; height: {play * 0.4}px"></span>
			{:else}
				<Icon name={playback.playing ? 'pause' : 'play'} size={Math.round(play * 0.5)} />
			{/if}
		</button>
		<button type="button" class="tbtn" style="--s: {skip}px" aria-label="Next" title="Next" disabled={!has} onclick={() => playback.next()}><Icon name="next" size={Math.round(skip * 0.62)} /></button>
		{#if extras}
			<button type="button" class="tbtn {playback.q.repeat !== 'off' ? 'on' : ''}" style="--s: {small}px" aria-pressed={playback.q.repeat !== 'off'} aria-label="Repeat" title={repeatLabel} disabled={!has} onclick={() => playback.cycleRepeat()}><Icon name={playback.q.repeat === 'one' ? 'repeat-one' : 'repeat'} size={Math.round(small * 0.5)} /></button>
		{/if}
	</div>
{/snippet}

{#snippet lyricsBtn(size: number, touch: boolean)}
	<StageButton icon="lyrics" label="Lyrics" title={hasLyrics ? 'Lyrics (L)' : 'No lyrics for this song'} {size} {touch} active={fullscreen.lyrics && hasLyrics} disabled={!hasLyrics} onclick={toggleStageLyrics} />
{/snippet}
{#snippet queueBtn(size: number, touch: boolean)}
	<StageButton icon="queue-music" label="Up next" title="Up next (Q)" {size} {touch} active={fullscreen.upNext} onclick={toggleStageUpNext} />
{/snippet}
{#snippet styleBtn(size: number, touch: boolean, dup = false)}
	<StageButton icon="sparkle" label="Visualizer style" title="Visualizer style (V)" {size} {touch} onclick={onstyle} data-style-button tabindex={dup ? -1 : undefined} />
{/snippet}

<div class="flex h-full flex-col justify-end" data-dock>
	{#if g.mode === 'phoneLandscape'}
		<SeekBar pos={playback.positionMs} duration={dur} onseek={(ms) => playback.seek(ms)} times="below" remaining height={24} />
		<div class="mt-1 flex items-center gap-2">
			{@render lyricsBtn(36, true)}
			{@render queueBtn(36, true)}
			<div class="min-w-0 flex-1" bind:clientWidth={row}>{@render transport(56, true, true, row >= 240)}</div>
			{@render styleBtn(36, true)}
		</div>
	{:else if g.phoneDock}
		<SeekBar pos={playback.positionMs} duration={dur} onseek={(ms) => playback.seek(ms)} times="below" remaining height={24} />
		<div class="mt-1">{@render transport(72, true, false, true)}</div>
		<div class="mt-2 flex items-center justify-evenly">
			{@render lyricsBtn(40, true)}
			{@render queueBtn(40, true)}
			{@render styleBtn(40, true)}
			<QualityChip />
		</div>
	{:else}
		<SeekBar pos={playback.positionMs} duration={dur} onseek={(ms) => playback.seek(ms)} times="inline" height={28} />
		<div class="mt-2 flex h-[72px] items-center" bind:clientWidth={row}>
			<div class="flex min-w-0 flex-1 items-center gap-3">
				{#if t}
					<StageButton icon={liked ? 'heart-fill' : 'heart'} label={liked ? 'Remove from Liked Songs' : 'Save to Liked Songs'} active={liked} onclick={like} />
				{/if}
				<QualityChip />
				{#if why}<span class="min-w-0 truncate text-caption text-warn" title={why}>{why}</span>{/if}
			</div>
			{@render transport(64, false, false, plan.extras)}
			<div class="flex min-w-0 flex-1 items-center justify-end gap-1">
				{@render lyricsBtn(40, false)}
				{@render queueBtn(40, false)}
				{#if roomForPill && ambient}<AmbientPill />{/if}
				<!-- With a top bar, its style and exit buttons are the keyboard's; these two are for the mouse. -->
				{@render styleBtn(40, false, !!g.topBar)}
				<span class="w-2"></span>
				{#if plan.volume}
					<button type="button" class="tbtn text-fg/80" style="--s: 36px" aria-label={vol === 0 ? 'Unmute' : 'Mute'} title={vol === 0 ? 'Unmute' : 'Mute'} onclick={mute}><Icon name={vol === 0 ? 'volume-off' : vol < 0.5 ? 'volume-down' : 'volume-up'} size={20} /></button>
				{/if}
				{#if plan.slider}
					<input type="range" min="0" max="1" step="0.01" value={vol} oninput={(e) => playback.setVolume(Number(e.currentTarget.value))} class="vol mr-2 w-[120px]" style="--v: {vol * 100}%" aria-label="Volume" />
				{/if}
				<StageButton icon="fullscreen-exit" label="Exit full screen" title="Exit full screen (Esc)" size={40} onclick={exitFullscreen} tabindex={g.topBar ? -1 : undefined} />
			</div>
		</div>
	{/if}
</div>

<style>
	.tbtn {
		position: relative;
		display: inline-grid;
		place-items: center;
		flex-shrink: 0;
		width: var(--s);
		height: var(--s);
		border-radius: 999px;
		color: var(--m-fg);
		transition:
			background-color var(--dur-fast),
			color var(--dur-fast),
			transform var(--dur-instant) var(--ease-emphasized);
	}
	.tbtn:hover:not(:disabled) {
		background: rgb(255 255 255 / 0.08);
	}
	.tbtn:active:not(:disabled) {
		transform: scale(0.92);
	}
	.tbtn:disabled {
		opacity: 0.35;
	}
	.tbtn[aria-pressed='false'] {
		color: rgb(247 246 248 / 0.75);
	}
	.tbtn.on {
		color: var(--m-accent-strong);
	}
	.tbtn.on::after {
		content: '';
		position: absolute;
		bottom: 2px;
		left: 50%;
		width: 4px;
		height: 4px;
		margin-left: -2px;
		border-radius: 999px;
		background: var(--m-accent);
	}
	.spin {
		animation: m-spin 0.8s linear infinite;
	}
	.vol {
		appearance: none;
		height: 18px;
		background: transparent;
		cursor: pointer;
	}
	.vol::-webkit-slider-runnable-track {
		height: 3px;
		border-radius: 999px;
		background: linear-gradient(90deg, var(--m-fg) var(--v), rgb(255 255 255 / 0.2) var(--v));
	}
	.vol::-moz-range-track {
		height: 3px;
		border-radius: 999px;
		background: linear-gradient(90deg, var(--m-fg) var(--v), rgb(255 255 255 / 0.2) var(--v));
	}
	.vol::-webkit-slider-thumb {
		appearance: none;
		width: 12px;
		height: 12px;
		margin-top: -4.5px;
		border-radius: 999px;
		background: var(--m-fg);
	}
	.vol::-moz-range-thumb {
		width: 12px;
		height: 12px;
		border: none;
		border-radius: 999px;
		background: var(--m-fg);
	}
	@media (prefers-reduced-motion: reduce) {
		.spin {
			animation-duration: 2.4s;
		}
	}
</style>
