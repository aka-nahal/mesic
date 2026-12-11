<script lang="ts">
	// Queue: what plays now, what comes next (drag or ↑/↓ on the handle to reorder, × removes, a row
	// click jumps to it) and what already played.
	import { tick } from 'svelte';
	import { fmtTime } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { settings } from '$lib/settings.svelte';
	import { totalDuration } from '$lib/playlists';
	import { openSheet, ui } from '$lib/ui.svelte';
	import Cover from '$lib/components/Cover.svelte';
	import EmptyState from '$lib/components/EmptyState.svelte';
	import EqBars from '$lib/components/EqBars.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import PageHeader from '$lib/components/PageHeader.svelte';
	import QualityChip from '$lib/components/quality/QualityChip.svelte';

	const ROW = 60;
	let drag = $state<{ from: number; dy: number } | null>(null);
	let startY = 0;
	let announce = $state('');
	let showPlayed = $state(false);
	let list = $state<HTMLElement>();
	/** Just dropped: rows jump to their new places without sliding. */
	let settling = $state(false);

	const items = $derived(playback.q.items);
	const index = $derived(playback.q.index);
	const current = $derived(index >= 0 ? items[index] : null);
	/** Absolute queue positions of the songs still to come. */
	const nextUp = $derived(items.map((it, i) => ({ it, i })).filter((x) => x.i > index));
	const played = $derived(items.map((it, i) => ({ it, i })).filter((x) => x.i < index));
	const leftMs = $derived(nextUp.reduce((s, x) => s + (x.it.track.duration_ms || 0), 0) + Math.max(0, (current?.track.duration_ms ?? 0) - playback.positionMs));
	const caption = $derived.by(() => {
		if (!items.length) return undefined;
		const parts = [`${items.length} ${items.length === 1 ? 'song' : 'songs'}`];
		if (leftMs > 0) parts.push(`${totalDuration(leftMs)} to go`);
		if (playback.q.repeat === 'one') parts.push('repeating this song');
		else if (playback.q.repeat === 'all') parts.push('repeating the queue');
		if (playback.shuffle) parts.push('shuffled');
		return parts.join(' · ');
	});
	const fromLine = $derived(playback.from ? `From ${playback.from.title}` : 'Songs you queued');

	// ---------- pointer drag ----------
	const target = (d: { from: number; dy: number }) => Math.max(index + 1, Math.min(items.length - 1, d.from + Math.round(d.dy / ROW)));
	function down(e: PointerEvent, i: number) {
		if (e.button !== 0) return;
		(e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
		startY = e.clientY;
		drag = { from: i, dy: 0 };
	}
	function moveDrag(e: PointerEvent) {
		if (drag) drag.dy = e.clientY - startY;
	}
	function up() {
		if (!drag) return;
		const d = drag;
		const to = target(d);
		settling = true;
		drag = null;
		requestAnimationFrame(() => requestAnimationFrame(() => (settling = false)));
		if (to !== d.from) {
			const t = items[d.from].track.title;
			playback.move(d.from, to);
			announce = `Moved ${t} to position ${to - index} of ${items.length - index - 1}`;
		}
	}
	/** How far a row slides out of the way while another is dragged over it. */
	function shift(i: number): number {
		if (!drag || i === drag.from) return 0;
		const to = target(drag);
		if (drag.from < to && i > drag.from && i <= to) return -ROW;
		if (drag.from > to && i < drag.from && i >= to) return ROW;
		return 0;
	}

	// ---------- keyboard ----------
	async function keyMove(e: KeyboardEvent, i: number) {
		const by = e.key === 'ArrowUp' ? -1 : e.key === 'ArrowDown' ? 1 : 0;
		if (!by) return;
		e.preventDefault();
		const to = i + by;
		if (to <= index || to >= items.length) return;
		const key = items[i].key;
		const t = items[i].track.title;
		playback.move(i, to);
		announce = `Moved ${t} to position ${to - index} of ${items.length - index - 1}`;
		await tick();
		list?.querySelector<HTMLElement>(`[data-handle="${key}"]`)?.focus();
	}

	function clearNext() {
		for (let i = items.length - 1; i > index; i--) playback.remove(i);
		announce = 'Cleared the songs after this one';
	}
</script>

<svelte:head><title>Queue · Mesic</title></svelte:head>

<PageHeader title="Queue" {caption}>
	{#snippet actions()}
		<button onclick={() => playback.toggleShuffle()} aria-label="Shuffle" aria-pressed={playback.shuffle} class="icon-btn" title="Shuffle"><Icon name="shuffle" /></button>
		<button onclick={() => playback.cycleRepeat()} aria-label="Repeat: {playback.q.repeat}" aria-pressed={playback.q.repeat !== 'off'} class="icon-btn" title="Repeat: {playback.q.repeat}"><Icon name={playback.q.repeat === 'one' ? 'repeat-one' : 'repeat'} /></button>
	{/snippet}
</PageHeader>

<p class="sr-only" aria-live="polite">{announce}</p>

{#if !items.length || !current}
	<EmptyState icon="queue-music" title="Your queue is empty" body="Play an album, a playlist or a song and what comes next shows up here.">
		{#snippet action()}<a href="/search" class="btn btn-primary"><Icon name="search" size={18} />Browse music</a>{/snippet}
	</EmptyState>
{:else}
	<div class="flex flex-col gap-8 pb-10">
		<section aria-labelledby="q-now">
			<h2 id="q-now" class="eyebrow mb-3 text-accent-strong">Now playing</h2>
			<div class="relative flex items-center gap-4 overflow-hidden rounded-lg border border-accent/40 bg-accent/10 p-3 pr-4">
				<button type="button" onclick={() => openSheet()} class="flex min-w-0 flex-1 items-center gap-4 text-left" aria-label="Open now playing: {current.track.title}">
					<Cover id={current.track.cover_id} size={160} radius="art" class="h-16 w-16 shrink-0 shadow-card" />
					<span class="min-w-0 flex-1">
						<span class="block truncate text-title text-accent-strong">{current.track.title}</span>
						<span class="block truncate text-body-sm text-fg-2">{current.track.artist} · {current.track.album}</span>
					</span>
				</button>
				{#if ui.wide}<QualityChip dense detail class="shrink-0" />{/if}
				<EqBars playing={playback.playing} size={18} class="shrink-0" />
				<button type="button" class="play-btn h-10 w-10 shrink-0" onclick={() => playback.toggle()} aria-label={playback.playing ? 'Pause' : 'Play'}><Icon name={playback.playing ? 'pause' : 'play'} size={22} /></button>
			</div>
		</section>

		<section aria-labelledby="q-next">
			<div class="mb-2 flex items-end justify-between gap-3">
				<div class="min-w-0">
					<h2 id="q-next" class="eyebrow text-accent-strong">Next up</h2>
					<p class="mt-0.5 truncate text-body-sm text-fg-2">{fromLine}</p>
				</div>
				{#if nextUp.length}<button type="button" class="btn btn-ghost h-9 shrink-0 px-4" onclick={clearNext}>Clear</button>{/if}
			</div>
			{#if nextUp.length}
				<ul bind:this={list} class="relative" aria-label="Next up">
					{#each nextUp as { it, i } (it.key)}
						{@const dragging = drag?.from === i}
						<li
							class="row group flex items-center gap-3 rounded-sm px-2 {dragging ? 'z-10 bg-raised shadow-float' : 'hover:bg-fg/6'}"
							style="height: {ROW}px; transform: translateY({dragging ? drag!.dy : shift(i)}px); {dragging || settling ? 'transition: none' : ''}"
						>
							<button class="flex min-w-0 flex-1 items-center gap-3 text-left" onclick={() => playback.jump(i)} aria-label="Play {it.track.title}">
								<span class="relative shrink-0">
									<Cover id={it.track.cover_id} size={96} radius="art-sm" class="h-11 w-11" />
									<span class="absolute inset-0 grid place-items-center rounded-art-sm bg-black/45 text-white opacity-0 transition-opacity group-hover:opacity-100" aria-hidden="true"><Icon name="play" size={20} /></span>
								</span>
								<span class="min-w-0 flex-1">
									<span class="block truncate text-body-strong">{it.track.title}</span>
									<span class="block truncate text-body-sm text-fg-2">{it.track.artist}</span>
								</span>
							</button>
							{#if ui.wide}<span class="numeric w-12 shrink-0 text-right">{fmtTime(it.track.duration_ms)}</span>{/if}
							<button onclick={() => playback.remove(i)} aria-label="Remove {it.track.title} from queue" class="icon-btn icon-btn-sm shrink-0 {ui.wide ? 'opacity-0 group-hover:opacity-100 focus-visible:opacity-100' : ''}"><Icon name="close" size={18} /></button>
							<button
								data-handle={it.key}
								class="icon-btn icon-btn-sm shrink-0 cursor-grab touch-none active:cursor-grabbing"
								aria-label="Reorder {it.track.title}, position {i - index} of {nextUp.length}. Use the up and down arrow keys to move it."
								onpointerdown={(e) => down(e, i)}
								onpointermove={moveDrag}
								onpointerup={up}
								onpointercancel={up}
								onkeydown={(e) => keyMove(e, i)}
							>
								<Icon name="drag" size={20} />
							</button>
						</li>
					{/each}
				</ul>
			{:else}
				<p class="rounded-lg bg-fg/[0.04] px-5 py-4 text-body-sm text-fg-2">Nothing after this song. Use “Add to queue” on any song to line it up.</p>
			{/if}
		</section>

		{#if settings.autoplay}
			<p class="flex items-center gap-3 rounded-lg bg-fg/[0.04] px-5 py-4 text-body-sm text-fg-2"><Icon name="radio" size={20} class="shrink-0" />Autoplay is on: similar songs keep playing when the queue runs out.</p>
		{/if}

		{#if played.length}
			<section aria-labelledby="q-played">
				<button type="button" class="flex w-full items-center gap-2 py-1 text-left" aria-expanded={showPlayed} aria-controls="q-played-list" onclick={() => (showPlayed = !showPlayed)}>
					<h2 id="q-played" class="eyebrow">Played · {played.length}</h2>
					<Icon name="chevron-down" size={20} class="text-fg-2 transition-transform duration-200 {showPlayed ? 'rotate-180' : ''}" />
				</button>
				{#if showPlayed}
					<ul id="q-played-list" class="mt-2">
						{#each played as { it, i } (it.key)}
							<li class="group flex h-14 items-center gap-3 rounded-sm px-2 hover:bg-fg/6">
								<button class="flex min-w-0 flex-1 items-center gap-3 text-left opacity-60 transition-opacity group-hover:opacity-100" onclick={() => playback.jump(i)} aria-label="Play {it.track.title} again">
									<Cover id={it.track.cover_id} size={96} radius="art-sm" class="h-10 w-10 shrink-0" />
									<span class="min-w-0 flex-1">
										<span class="block truncate text-body-strong text-fg-2">{it.track.title}</span>
										<span class="block truncate text-body-sm text-fg-3">{it.track.artist}</span>
									</span>
								</button>
								<button onclick={() => playback.remove(i)} aria-label="Remove {it.track.title} from queue" class="icon-btn icon-btn-sm shrink-0 {ui.wide ? 'opacity-0 group-hover:opacity-100 focus-visible:opacity-100' : ''}"><Icon name="close" size={18} /></button>
							</li>
						{/each}
					</ul>
				{/if}
			</section>
		{/if}
	</div>
{/if}

<style>
	.row {
		position: relative;
		transition: transform var(--dur-medium) var(--ease-emphasized);
	}
	@media (prefers-reduced-motion: reduce) {
		.row {
			transition: none;
		}
	}
</style>
