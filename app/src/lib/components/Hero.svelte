<script lang="ts">
	// Collection header (album, playlist, mix, artist, Liked Songs): the cover's palette washes down
	// from the top, art beside (desktop) or above (phone) the title, then the actions row with the
	// big play button (right on desktop, left on phone).
	import type { Snippet } from 'svelte';
	import { usePalette } from '$lib/palette.svelte';
	import { ui, usePanelWash } from '$lib/ui.svelte';
	import Icon from './Icon.svelte';

	let {
		coverId,
		kind,
		title,
		art,
		meta,
		description,
		actions,
		onplay,
		onshuffle,
		playing = false,
		round = false,
		class: cls = ''
	}: {
		/** Palette source (null: brand colours). */
		coverId?: string | null;
		/** Overline: "ALBUM", "PLAYLIST", ... */
		kind: string;
		title: string;
		/** The artwork (sized by the hero: fill the box). */
		art: Snippet;
		/** "Artist · 2021 · 12 songs · 42 min". */
		meta?: Snippet;
		/** Under the title, before meta (playlist descriptions). */
		description?: Snippet;
		/** Other actions on the left of the actions row (icon buttons, chips, menus). */
		actions?: Snippet;
		onplay?: () => void;
		onshuffle?: () => void;
		/** This collection is what plays (the button shows Pause). */
		playing?: boolean;
		round?: boolean;
		class?: string;
	} = $props();

	const pal = usePalette(() => coverId);
	const WASH = 'linear-gradient(180deg, var(--pal-backdrop) 0%, color-mix(in srgb, var(--pal-backdrop) 40%, transparent) 55%, transparent 100%)';
	// Desktop: the panel paints the wash, so it reaches past the scrollbar gutter.
	usePanelWash(() => `${pal.vars}; background-image: ${WASH}; background-size: 100% 392px`);
</script>

<section class="relative {cls}" style={pal.vars}>
	<!-- phones: from above the Back row down -->
	{#if !ui.wide}<div class="pointer-events-none absolute inset-x-0 -top-20 -mx-4 h-[408px]" style="background: {WASH}" aria-hidden="true"></div>{/if}
	<div class="relative flex gap-6 pt-6 {ui.wide ? 'flex-row items-end pt-10' : 'flex-col items-center text-center'}">
		<div class="shrink-0 overflow-hidden shadow-art {round ? 'rounded-full' : 'rounded-art-hero'} {ui.wide ? 'h-[232px] w-[232px]' : 'h-[200px] w-[200px]'}" style="--art-tint: color-mix(in srgb, var(--pal-glow) 45%, transparent)">
			{@render art()}
		</div>
		<div class="min-w-0 flex-1 {ui.wide ? 'pb-1' : ''}">
			<p class="eyebrow text-fg">{kind}</p>
			<h1 class="hero-title mt-2 line-clamp-2 break-words" {title}>{title}</h1>
			{#if description}<div class="mt-3">{@render description()}</div>{/if}
			{#if meta}<div class="mt-3 flex flex-wrap items-center gap-x-1.5 gap-y-1 text-body-sm text-fg-2 {ui.wide ? '' : 'justify-center'}">{@render meta()}</div>{/if}
		</div>
	</div>
	<div class="relative mt-6 flex items-center gap-2 {ui.wide ? 'flex-row-reverse' : ''}">
		{#if onplay}
			<button type="button" class="play-btn play-btn-accent h-14 w-14" onclick={onplay} aria-label={playing ? 'Pause' : `Play ${title}`}><Icon name={playing ? 'pause' : 'play'} size={30} /></button>
		{/if}
		{#if onshuffle}
			<button type="button" class="icon-btn" onclick={onshuffle} aria-label="Shuffle {title}"><Icon name="shuffle" /></button>
		{/if}
		{#if actions}<div class="flex min-w-0 flex-1 flex-wrap items-center gap-1 {ui.wide ? '' : ''}">{@render actions()}</div>{/if}
	</div>
</section>
