<script lang="ts">
	import { fmtTime } from '$lib/api';
	import { history } from '$lib/social';
	import { playback } from '$lib/playback.svelte';
	import type { HistoryEntry } from '$lib/types';
	import Cover from '$lib/components/Cover.svelte';

	let items = $state<HistoryEntry[]>([]);
	let done = $state(false);
	let busy = $state(false);
	let error = $state('');

	async function more() {
		if (busy || done) return;
		busy = true;
		try {
			const page = await history(items.at(-1)?.played_at, 50);
			items.push(...page);
			if (page.length < 50) done = true;
		} catch (e) {
			error = String(e);
		} finally {
			busy = false;
		}
	}
	$effect(() => void more());

	const day = (ts: number) => new Date(ts * 1000).toLocaleDateString([], { weekday: 'long', month: 'short', day: 'numeric' });
	const time = (ts: number) => new Date(ts * 1000).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
</script>

<div class="mt-6 mb-5 flex flex-wrap items-end justify-between gap-3">
	<h1 class="h-display text-4xl lg:text-5xl">History</h1>
	<a href="/wrapped" class="rounded-full bg-mist px-3 py-1 text-sm font-semibold text-pink-text transition-colors hover:bg-tint">Your Wrapped</a>
</div>
<ul>
	{#each items as h, i (h.id)}
		{#if i === 0 || day(items[i - 1].played_at) !== day(h.played_at)}
			<li class="mt-5 mb-1 px-1 text-xs font-bold tracking-[0.16em] text-pink-text uppercase">{day(h.played_at)}</li>
		{/if}
		<li>
			<button class="flex w-full items-center gap-3 rounded-2xl p-1.5 text-left transition-colors hover:bg-mist" onclick={() => playback.playTracks([h.track])} aria-label="Play {h.track.title}">
				<Cover id={h.track.cover_id} size={96} class="h-11 w-11 shrink-0 shadow-pink" />
				<span class="min-w-0 flex-1">
					<span class="block truncate text-sm font-semibold">{h.track.title}</span>
					<span class="block truncate text-xs text-muted">{h.track.artist}{h.device_name ? ` · ${h.device_name}` : ''}</span>
				</span>
				<span class="shrink-0 text-right text-xs text-muted">{time(h.played_at)}<br />{h.skipped ? 'skipped' : fmtTime(h.listened_ms)}</span>
			</button>
		</li>
	{:else}
		{#if !busy}<li class="text-muted">Nothing played yet.</li>{/if}
	{/each}
</ul>
{#if error}<p class="text-bad" role="alert">{error}</p>{/if}
{#if !done && items.length}
	<button onclick={more} disabled={busy} class="mt-4 w-full rounded-full bg-mist py-2 text-sm font-semibold text-pink-text transition-colors hover:bg-tint">{busy ? 'Loading…' : 'Show more'}</button>
{/if}
