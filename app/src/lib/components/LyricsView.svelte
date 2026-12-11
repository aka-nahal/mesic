<script lang="ts">
	// Lyrics, shared by Now Playing and the full-screen stage. Synced: the active line in full
	// colour, the rest dimmed (opacity only, no colour flashing), centred by a smooth scroll that
	// pauses for 4 s after you scroll yourself; a line click seeks. Unsynced: plain paragraphs.
	import { lineAt, lyricsSourceLabel } from '$lib/lyrics';
	import { theme } from '$lib/theme.svelte';
	import type { Lyrics } from '$lib/types';

	let {
		lyrics,
		positionMs,
		size = 'panel',
		onseek,
		class: cls = ''
	}: { lyrics: Lyrics; positionMs: number; size?: 'panel' | 'sheet' | 'stage'; onseek?: (ms: number) => void; class?: string } = $props();

	const px = $derived(size === 'stage' ? 'var(--lyric-size, 32px)' : size === 'sheet' ? '26px' : '22px');
	const active = $derived(lyrics.synced ? lineAt(lyrics.lines, positionMs) : -1);
	let box = $state<HTMLElement>();
	let userScrolled = 0;
	const mark = () => (userScrolled = Date.now());
	$effect(() => {
		const i = active;
		if (i < 0 || !box || Date.now() - userScrolled < 4000) return;
		const el = box.querySelector<HTMLElement>(`[data-line="${i}"]`);
		if (!el) return;
		const top = el.offsetTop - box.clientHeight / 2 + el.offsetHeight / 2;
		box.scrollTo({ top, behavior: theme.reducedMotion ? 'auto' : 'smooth' });
	});
</script>

<div bind:this={box} role="region" onwheel={mark} ontouchmove={mark} class="lyrics relative min-h-0 overflow-y-auto overscroll-contain {cls}" aria-label="Lyrics" style="--lsize: {px}">
	{#if lyrics.synced}
		<div class="flex flex-col gap-[0.55em] py-[30%] font-extrabold" style="font-size: var(--lsize); line-height: 1.22; letter-spacing: -0.02em">
			{#each lyrics.lines as l, i (i)}
				<button
					type="button"
					data-line={i}
					class="line block rounded-sm text-left transition-opacity duration-[280ms] hover:opacity-100 {i === active ? 'opacity-100' : 'opacity-40'}"
					aria-current={i === active ? 'true' : undefined}
					onclick={() => l.time_ms !== null && onseek?.(l.time_ms)}>{l.text || '♪'}</button
				>
			{/each}
		</div>
	{:else}
		<div class="flex flex-col gap-4 py-6 text-[18px] leading-relaxed font-semibold text-fg-2">
			{#each lyrics.lines as l, i (i)}<p>{l.text}</p>{/each}
		</div>
	{/if}
	{#if lyrics.source}<p class="pb-8 text-caption text-fg-3">{lyricsSourceLabel(lyrics.source)}</p>{/if}
</div>

<style>
	.lyrics {
		scrollbar-width: none;
	}
	.lyrics::-webkit-scrollbar {
		display: none;
	}
</style>
