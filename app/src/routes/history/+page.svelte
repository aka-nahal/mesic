<script lang="ts">
	// History: what you played, newest first, grouped by day under sticky headers with each day's
	// plays and minutes. A row plays from that song on; "Show more" loads 50 more.
	import { fmtTime } from '$lib/api';
	import { dayLabel } from '$lib/greeting';
	import { createPager } from '$lib/pager.svelte';
	import { history } from '$lib/social';
	import { playback } from '$lib/playback.svelte';
	import type { HistoryEntry } from '$lib/types';
	import { ui } from '$lib/ui.svelte';
	import Cover from '$lib/components/Cover.svelte';
	import EmptyState from '$lib/components/EmptyState.svelte';
	import EqBars from '$lib/components/EqBars.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import PageHeader from '$lib/components/PageHeader.svelte';
	import Skeleton from '$lib/components/Skeleton.svelte';

	// Loads the first page once (not tracked by the effect: a failure stays up until Try again).
	const pager = createPager(history, (h: HistoryEntry) => h.played_at, 50);
	$effect(() => void pager.more());
	const items = $derived(pager.items);
	const more = () => pager.more();

	const now = new Date();
	const days = $derived.by(() => {
		const out: { label: string; entries: { h: HistoryEntry; i: number }[]; ms: number }[] = [];
		items.forEach((h, i) => {
			const label = dayLabel(new Date(h.played_at * 1000), now);
			let d = out.at(-1);
			if (!d || d.label !== label) out.push((d = { label, entries: [], ms: 0 }));
			d.entries.push({ h, i });
			d.ms += h.listened_ms;
		});
		return out;
	});
	const time = (ts: number) => new Date(ts * 1000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
	const minutes = (ms: number) => `${Math.max(1, Math.round(ms / 60000))} min listened`;

	function play(i: number) {
		const t = items[i].track;
		if (playback.current?.id === t.id && playback.from?.kind === 'history') return void playback.toggle();
		void playback.playTracks(
			items.slice(i).map((h) => h.track),
			0,
			false,
			{ kind: 'history', title: 'History', href: '/history' }
		);
	}
</script>

<svelte:head><title>History · Mesic</title></svelte:head>

<PageHeader title="History" overline="Recently played" caption="What you played, newest first.">
	{#snippet actions()}
		<a href="/wrapped" class="btn btn-secondary {ui.wide ? '' : 'h-10 px-4'}"><Icon name="wrapped" size={20} />{ui.wide ? 'Your Wrapped' : 'Wrapped'}</a>
	{/snippet}
</PageHeader>

{#if !pager.started || (pager.busy && !items.length)}
	<Skeleton kind="rows" count={10} />
{:else if pager.failed && !items.length}
	<EmptyState icon="error" title="History didn't load" body="Check your connection to the server and try again.">
		{#snippet action()}<button type="button" class="btn btn-secondary" onclick={more}><Icon name="refresh" size={20} />Try again</button>{/snippet}
	</EmptyState>
{:else if !items.length}
	<EmptyState icon="history" title="Nothing played yet" body="Songs you play show up here, newest first.">
		{#snippet action()}<a href="/search" class="btn btn-secondary"><Icon name="search" size={20} />Find something to play</a>{/snippet}
	</EmptyState>
{:else}
	{#each days as d (d.label)}
		<section aria-label={d.label} class="mb-4">
			<h2 class="sticky top-0 z-10 -mx-2 flex items-baseline justify-between gap-3 px-2 pt-3 pb-2 {ui.wide ? 'bg-surface' : 'bg-bg'}">
				<span class="text-title-lg">{d.label}</span>
				<span class="text-caption text-fg-2">{d.entries.length} {d.entries.length === 1 ? 'play' : 'plays'} · {minutes(d.ms)}</span>
			</h2>
			<ul>
				{#each d.entries as { h, i } (h.id)}
					{@const cur = playback.current?.id === h.track.id}
					<li>
						<button type="button" class="group flex h-16 w-full items-center gap-3 rounded-sm px-2 text-left transition-colors hover:bg-fg/6 focus-visible:bg-fg/6" onclick={() => play(i)} aria-label="Play {h.track.title} by {h.track.artist}, played at {time(h.played_at)}">
							<span class="numeric w-[4.25rem] shrink-0 whitespace-nowrap text-fg-3">{time(h.played_at)}</span>
							<span class="relative shrink-0">
								<Cover id={h.track.cover_id} size={96} radius="art-sm" class="h-11 w-11" />
								{#if cur}<span class="absolute inset-0 grid place-items-center rounded-art-sm bg-black/45"><EqBars playing={playback.playing} /></span>{:else}<span class="absolute inset-0 hidden place-items-center rounded-art-sm bg-black/45 text-white group-hover:grid"><Icon name="play" size={22} /></span>{/if}
							</span>
							<span class="min-w-0 flex-1">
								<span class="block truncate text-body-strong {cur ? 'text-accent-strong' : h.skipped ? 'text-fg-2' : ''}">{h.track.title}</span>
								<span class="block truncate text-body-sm text-fg-2">{h.track.artist} · {#if h.device_name}<span class="sm:hidden">{h.device_name}</span><span class="max-sm:hidden">{h.track.album}</span>{:else}{h.track.album}{/if}</span>
							</span>
							<span class="flex shrink-0 flex-col items-end gap-1">
								{#if h.skipped}<span class="tag text-fg-3">Skipped</span>{:else}<span class="numeric">{fmtTime(h.listened_ms)}</span>{/if}
								{#if h.device_name}<span class="hidden max-w-48 items-center gap-1 truncate text-caption text-fg-3 sm:flex"><Icon name="devices" size={13} />{h.device_name}</span>{/if}
							</span>
						</button>
					</li>
				{/each}
			</ul>
		</section>
	{/each}
	{#if pager.failed}<p class="mt-2 text-body-sm text-bad" role="alert">More history didn't load.</p>{/if}
	{#if !pager.done}
		<div class="mt-4 flex justify-center">
			<button type="button" onclick={more} disabled={pager.busy} class="btn btn-secondary min-w-40">
				{#if pager.busy}<span class="h-4 w-4 animate-spin rounded-full border-2 border-fg/25 border-t-fg" aria-hidden="true"></span>Loading…{:else}{pager.failed ? 'Try again' : 'Show more'}{/if}
			</button>
		</div>
	{:else}
		<p class="mt-6 text-center text-caption text-fg-3">That's everything.</p>
	{/if}
{/if}
