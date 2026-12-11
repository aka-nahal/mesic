<script lang="ts">
	// "New in your library": a carousel of the newest albums lit by each cover's palette. Advances
	// every 8 s (not while hovered or focused, nor with reduced motion), cross-fades between slides,
	// swipes sideways on touch screens. Always the dark palette tones, with white text, in both themes.
	import { api } from '$lib/api';
	import { paletteVars } from '$lib/palette';
	import { usePalette } from '$lib/palette.svelte';
	import { playback } from '$lib/playback.svelte';
	import { theme } from '$lib/theme.svelte';
	import { toastError } from '$lib/toast.svelte';
	import type { Album } from '$lib/types';
	import { ui } from '$lib/ui.svelte';
	import Cover from '../Cover.svelte';
	import Icon from '../Icon.svelte';
	import { playingFrom } from './QuickPicks.svelte';

	let { albums }: { albums: Album[] } = $props();

	let index = $state(0);
	let held = $state(false);
	const cur = $derived(albums[Math.min(index, albums.length - 1)]);
	const pal = usePalette(() => cur?.cover_id);
	const go = (i: number) => (index = (i + albums.length) % albums.length);

	$effect(() => {
		if (albums.length < 2 || held || theme.reducedMotion) return;
		const t = setInterval(() => document.visibilityState === 'visible' && go(index + 1), 8000);
		return () => clearInterval(t);
	});

	async function play(a: Album, shuffle = false) {
		const href = `/album/${a.id}`;
		if (!shuffle && playingFrom(href)) return void playback.toggle();
		try {
			const { tracks } = await api.album(a.id);
			await playback.playTracks(tracks, shuffle ? Math.floor(Math.random() * tracks.length) : 0, shuffle, { kind: 'album', title: a.title, href });
		} catch (e) {
			toastError(e);
		}
	}

	const meta = (a: Album) => [a.artist, a.year, a.genre, `${a.track_count} ${a.track_count === 1 ? 'song' : 'songs'}`].filter(Boolean).join(' · ');

	// Touch: swipe sideways to change slides.
	let sx: number | null = null;
	const down = (e: PointerEvent) => e.pointerType !== 'mouse' && (sx = e.clientX);
	function up(e: PointerEvent) {
		if (sx === null) return;
		const dx = e.clientX - sx;
		sx = null;
		if (Math.abs(dx) > 50) go(index + (dx < 0 ? 1 : -1));
	}
</script>

{#if cur}
	<section
		class="spot relative overflow-hidden rounded-lg {ui.wide ? 'h-[264px]' : 'h-[196px]'}"
		style="{paletteVars(pal.palette, 'dark')}; background: linear-gradient(135deg, var(--pal-backdrop) 0%, var(--pal-deep) 100%)"
		aria-roledescription="carousel"
		aria-label="New in your library"
		onmouseenter={() => (held = true)}
		onmouseleave={() => (held = false)}
		onfocusin={() => (held = true)}
		onfocusout={() => (held = false)}
		onpointerdown={down}
		onpointerup={up}
		onpointercancel={() => (sx = null)}
	>
		<div class="pointer-events-none absolute -right-16 -bottom-24 h-72 w-[60%] rounded-full opacity-50 blur-3xl" style="background: var(--pal-glow)" aria-hidden="true"></div>
		<div class="pointer-events-none absolute inset-0 bg-gradient-to-r from-black/10 to-transparent" aria-hidden="true"></div>
		{#each albums as a, i (a.id)}
			<div
				class="slide absolute inset-0 flex items-center {ui.wide ? 'gap-8 p-8' : 'gap-4 p-4'} {i === index ? 'opacity-100' : 'pointer-events-none opacity-0'}"
				inert={i !== index}
				role="group"
				aria-roledescription="slide"
				aria-label="{i + 1} of {albums.length}: {a.title}"
			>
				<a href="/album/{a.id}" class="press shrink-0 overflow-hidden rounded-art shadow-art {ui.wide ? 'h-[200px] w-[200px]' : 'h-[132px] w-[132px]'}" style="--art-tint: color-mix(in srgb, var(--pal-glow) 50%, transparent)" aria-label="Go to {a.title}">
					<Cover id={a.cover_id} size={ui.wide ? 400 : 300} radius="none" class="h-full w-full" />
				</a>
				<div class="min-w-0 flex-1 text-white {ui.wide ? 'pr-24' : ''}">
					<p class="eyebrow text-white/75">New in your library</p>
					<h2 class="spot-title mt-1.5 line-clamp-2 break-words" title={a.title}>{a.title}</h2>
					<p class="mt-1.5 truncate text-body-sm text-white/80 {ui.wide ? 'text-[15px]' : ''}">{meta(a)}</p>
					<div class="flex items-center gap-2 {ui.wide ? 'mt-6' : 'mt-3'}">
						<button type="button" class="play-btn play-btn-accent {ui.wide ? 'h-[52px] w-[52px]' : 'h-11 w-11'}" onclick={() => play(a)} aria-label={playingFrom(`/album/${a.id}`) && playback.playing ? 'Pause' : `Play ${a.title}`}>
							<Icon name={playingFrom(`/album/${a.id}`) && playback.playing ? 'pause' : 'play'} size={ui.wide ? 28 : 24} />
						</button>
						<button type="button" class="icon-btn text-white/85 hover:!text-white" onclick={() => play(a, true)} aria-label="Shuffle {a.title}"><Icon name="shuffle" /></button>
						{#if ui.wide}<a href="/album/{a.id}" class="btn btn-ghost ml-2 h-9 px-4 text-[13px] text-white" style="box-shadow: inset 0 0 0 1px rgb(255 255 255 / .4)">Go to album</a>{/if}
					</div>
				</div>
			</div>
		{/each}
		{#if albums.length > 1}
			{#if ui.wide}
				<div class="absolute top-4 right-4 flex gap-2">
					<button type="button" class="icon-btn h-8 w-8 bg-black/25 text-white hover:!bg-black/40 hover:!text-white" onclick={() => go(index - 1)} aria-label="Previous album"><Icon name="chevron-left" size={20} /></button>
					<button type="button" class="icon-btn h-8 w-8 bg-black/25 text-white hover:!bg-black/40 hover:!text-white" onclick={() => go(index + 1)} aria-label="Next album"><Icon name="chevron-right" size={20} /></button>
				</div>
			{/if}
			<div class="absolute right-4 bottom-4 flex items-center gap-1.5" role="group" aria-label="Choose an album">
				{#each albums as a, i (a.id)}
					<button
						type="button"
						class="dot h-1.5 rounded-full transition-all duration-[280ms] {i === index ? 'w-5 bg-white' : 'w-1.5 bg-white/40 hover:bg-white/70'}"
						onclick={() => go(i)}
						aria-label="Show {a.title}"
						aria-current={i === index ? 'true' : undefined}
					></button>
				{/each}
			</div>
		{/if}
	</section>
{/if}

<style>
	.spot {
		transition:
			--pal-backdrop var(--dur-colour) var(--ease-standard),
			--pal-deep var(--dur-colour) var(--ease-standard),
			--pal-glow var(--dur-colour) var(--ease-standard);
		touch-action: pan-y;
	}
	.slide {
		transition: opacity var(--dur-slow) var(--ease-standard);
	}
	.spot-title {
		font-size: clamp(1.5rem, 0.6rem + 2.6vw, 3rem);
		font-weight: 900;
		letter-spacing: -0.035em;
		line-height: 1.02;
	}
	/* Dots stay small but their hit area does not. */
	.dot {
		position: relative;
	}
	.dot::before {
		content: '';
		position: absolute;
		inset: -8px -3px;
	}
	/* Touch: 44 px tall targets (the dots sit 12 px apart, so they can't be wider). */
	@media (pointer: coarse) {
		.dot::before {
			inset: -19px -3px;
		}
	}
</style>
