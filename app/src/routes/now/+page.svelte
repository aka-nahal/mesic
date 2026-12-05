<script lang="ts">
	import { api, coverUrl, fmtTime } from '$lib/api';
	import { dominantColor } from '$lib/color';
	import { lineAt } from '$lib/lyrics';
	import { playback } from '$lib/playback.svelte';
	import type { Lyrics } from '$lib/types';
	import Cover from '$lib/components/Cover.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Stars from '$lib/components/Stars.svelte';
	import { group, REACTIONS } from '$lib/group.svelte';
	import { share } from '$lib/social';
	import { ui } from '$lib/ui.svelte';
	import { isTauri } from '$lib/platform';

	const t = $derived(playback.current);
	let bg = $state('rgb(23,23,23)');
	let showLyrics = $state(false);
	let lyrics = $state<Lyrics | null>(null);
	let lyricsEl = $state<HTMLElement>();
	let dragX = 0;

	$effect(() => {
		const id = t?.id, cover = t?.cover_id;
		lyrics = null;
		coverUrl(cover, 600)?.then(dominantColor).then((c) => (bg = c)).catch(() => {});
		if (id) api.lyrics(id).then((l) => (lyrics = l)).catch(() => {});
	});

	const active = $derived(lyrics?.synced ? lineAt(lyrics.lines, playback.pos) : -1);
	$effect(() => {
		if (active >= 0) lyricsEl?.children[active]?.scrollIntoView({ block: 'center', behavior: 'smooth' });
	});

	function swipeEnd(e: PointerEvent) {
		const dx = e.clientX - dragX;
		if (dx < -60) playback.next();
		else if (dx > 60) playback.prev();
	}
</script>

<div class="fixed inset-0 z-30 flex flex-col items-center overflow-hidden px-6 [&>*]:w-full [&>*]:max-w-2xl pt-[env(safe-area-inset-top)] pb-[max(1rem,env(safe-area-inset-bottom))] transition-colors duration-700" style="background: linear-gradient(to bottom, {bg}, #0a0a0a 85%)">
	<div class="flex items-center justify-between py-3">
		<button onclick={() => history.back()} aria-label="Close now playing" class="p-2"><Icon name="down" size={28} /></button>
		{#if playback.remote}
			<a href={group.active ? '/group' : '/now'} class="truncate text-xs tracking-widest text-lime-300 uppercase">{playback.remote.label}</a>
		{:else}
			<span class="text-xs tracking-widest text-neutral-300 uppercase">Now playing</span>
		{/if}
		<a href={group.active ? '/group' : '/queue'} aria-label="Open queue" class="p-2"><Icon name="queue" /></a>
	</div>

	{#if t}
		<div class="flex min-h-0 flex-1 flex-col items-center justify-center">
			{#if showLyrics && lyrics}
				<div bind:this={lyricsEl} class="w-full flex-1 space-y-3 overflow-y-auto py-8 text-2xl font-semibold" aria-label="Lyrics">
					{#each lyrics.lines as l, i (i)}
						{#if l.time_ms !== null}
							<button class="block text-left transition-colors {i === active ? 'text-white' : 'text-white/40'}" onclick={() => playback.seek(l.time_ms!)}>{l.text || '♪'}</button>
						{:else}
							<p class="text-white/70">{l.text}</p>
						{/if}
					{/each}
				</div>
			{:else}
				<div class="relative aspect-square w-full max-w-md touch-pan-y" role="presentation" onpointerdown={(e) => (dragX = e.clientX)} onpointerup={swipeEnd}>
					<Cover id={t.cover_id} size={600} class="h-full w-full rounded-lg shadow-2xl" />
					{#each group.floating as f (f.id)}
						<span class="float pointer-events-none absolute bottom-4 text-4xl" style="left: {f.x}%" aria-hidden="true">{f.emoji}</span>
					{/each}
				</div>
			{/if}
		</div>

		<div class="mt-6 flex items-center gap-3">
			<div class="min-w-0 flex-1">
				<div class="truncate text-xl font-bold">{t.title}</div>
				<a href="/artist/{t.artist_id}" class="truncate text-neutral-300">{t.artist}</a>
			</div>
			{#if !group.guest && t.id && t.title !== 'Loading…'}<Stars trackId={t.id} />{/if}
			<button onclick={() => (showLyrics = !showLyrics)} aria-label="Lyrics" aria-pressed={showLyrics} disabled={!lyrics} class="p-2 disabled:opacity-30 {showLyrics ? 'text-lime-400' : ''}"><Icon name="lyrics" /></button>
		</div>

		<input type="range" min="0" max={t.duration_ms} value={playback.pos} onchange={(e) => playback.seek(Number(e.currentTarget.value))} aria-label="Seek" class="mt-4 w-full accent-white" />
		<div class="flex justify-between text-xs text-neutral-400"><span>{fmtTime(playback.pos)}</span><span>{fmtTime(t.duration_ms)}</span></div>
		{#if playback.error}<p class="text-sm text-red-400" role="alert">{playback.error}</p>{/if}

		<div class="mt-2 flex items-center justify-between">
			<button onclick={() => playback.toggleShuffle()} aria-label="Shuffle" aria-pressed={playback.shuffle} class="p-2 {playback.shuffle ? 'text-lime-400' : 'text-neutral-400'}"><Icon name="shuffle" /></button>
			<button onclick={() => playback.prev()} aria-label="Previous track" class="p-2"><Icon name="prev" size={36} /></button>
			<button onclick={() => playback.toggle()} aria-label={playback.isPlaying ? 'Pause' : 'Play'} class="rounded-full bg-white p-4 text-black"><Icon name={playback.isPlaying ? 'pause' : 'play'} size={36} /></button>
			<button onclick={() => playback.next()} aria-label="Next track" class="p-2"><Icon name="next" size={36} /></button>
			<button onclick={() => playback.cycleRepeat()} aria-label="Repeat: {playback.q.repeat}" class="relative p-2 {playback.q.repeat === 'off' ? 'text-neutral-400' : 'text-lime-400'}">
				<Icon name="repeat" />{#if playback.q.repeat === 'one'}<span class="absolute top-0 right-0 text-[10px] font-bold">1</span>{/if}
			</button>
		</div>
		<div class="mt-3 flex items-center justify-between">
			{#if isTauri}<button onclick={() => (ui.devicePicker = true)} aria-label="Devices" class="flex items-center gap-1 p-2 text-sm {playback.remote && !group.active ? 'text-lime-400' : 'text-neutral-400'}"><Icon name="devices" size={20} /></button>{:else}<span></span>{/if}
			{#if group.active}
				<div class="flex" role="group" aria-label="Reactions">
					{#each REACTIONS as e (e)}<button onclick={() => group.act({ type: 'group_react', emoji: e })} class="p-1.5 text-xl" aria-label="React {e}">{e}</button>{/each}
				</div>
			{/if}
			{#if !group.guest}<button onclick={() => share('track', t.id)} aria-label="Share {t.title}" class="p-2 text-neutral-400"><Icon name="share" size={20} /></button>{/if}
		</div>
	{:else}
		<p class="m-auto text-neutral-400">Nothing playing</p>
	{/if}
</div>

<style>
	.float {
		animation: float-up 2.6s ease-out forwards;
	}
	@keyframes float-up {
		from { transform: translateY(0) scale(0.8); opacity: 1; }
		to { transform: translateY(-220px) scale(1.5); opacity: 0; }
	}
	@media (prefers-reduced-motion: reduce) {
		.float { animation: none; opacity: 0.8; }
	}
</style>
