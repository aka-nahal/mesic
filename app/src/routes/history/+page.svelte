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

<div class="my-4 flex items-center justify-between">
	<h1 class="text-2xl font-bold">History</h1>
	<a href="/wrapped" class="rounded-full bg-neutral-800 px-3 py-1 text-sm">Your Wrapped</a>
</div>
<ul>
	{#each items as h, i (h.id)}
		{#if i === 0 || day(items[i - 1].played_at) !== day(h.played_at)}
			<li class="mt-4 mb-1 text-xs font-semibold tracking-wide text-neutral-400 uppercase">{day(h.played_at)}</li>
		{/if}
		<li>
			<button class="flex w-full items-center gap-3 rounded px-1 py-2 text-left hover:bg-neutral-900" onclick={() => playback.playTracks([h.track])} aria-label="Play {h.track.title}">
				<Cover id={h.track.cover_id} size={96} class="h-10 w-10 shrink-0" />
				<span class="min-w-0 flex-1">
					<span class="block truncate text-sm">{h.track.title}</span>
					<span class="block truncate text-xs text-neutral-400">{h.track.artist}{h.device_name ? ` · ${h.device_name}` : ''}</span>
				</span>
				<span class="shrink-0 text-right text-xs text-neutral-500">{time(h.played_at)}<br />{h.skipped ? 'skipped' : fmtTime(h.listened_ms)}</span>
			</button>
		</li>
	{:else}
		{#if !busy}<li class="text-neutral-400">Nothing played yet.</li>{/if}
	{/each}
</ul>
{#if error}<p class="text-red-400" role="alert">{error}</p>{/if}
{#if !done && items.length}
	<button onclick={more} disabled={busy} class="mt-4 w-full rounded-full bg-neutral-800 py-2 text-sm">{busy ? 'Loading…' : 'Show more'}</button>
{/if}
