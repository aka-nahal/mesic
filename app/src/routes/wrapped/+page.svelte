<script lang="ts">
	// Wrapped: a year (or a month) of listening, told in big numbers.
	import { wrapped } from '$lib/social';
	import { errorText } from '$lib/toast.svelte';
	import { playback } from '$lib/playback.svelte';
	import { usePalette } from '$lib/palette.svelte';
	import { ui } from '$lib/ui.svelte';
	import { fmtCount, listeningTime, minutesQuip, MONTHS, monthsOf, periodLabel, recentYears } from '$lib/wrapped';
	import type { Wrapped } from '$lib/types';
	import Cover from '$lib/components/Cover.svelte';
	import EmptyState from '$lib/components/EmptyState.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Menu, { type MenuItem } from '$lib/components/Menu.svelte';
	import GenreBars from '$lib/components/wrapped/GenreBars.svelte';
	import RankList, { type RankItem } from '$lib/components/wrapped/RankList.svelte';
	import StatTile from '$lib/components/wrapped/StatTile.svelte';

	const years = recentYears();
	let year = $state(years[0]);
	let month = $state<number | null>(null);
	let data = $state<Wrapped | null>(null);
	let error = $state('');
	let loading = $state(false);
	let monthOpen = $state(false);
	let monthBtn = $state<HTMLButtonElement>();
	let retry = $state(0);

	$effect(() => {
		const y = year, m = month;
		void retry;
		loading = true;
		error = '';
		wrapped(y, m)
			.then((w) => {
				if (y === year && m === month) data = w;
			})
			.catch((e) => {
				if (y === year && m === month) error = errorText(e);
			})
			.finally(() => {
				if (y === year && m === month) loading = false;
			});
	});

	function setYear(y: number) {
		year = y;
		if (month && !monthsOf(y).includes(month)) month = null;
	}
	const monthItems = $derived<MenuItem[]>([
		{ label: 'Whole year', icon: month === null ? 'check' : undefined, onclick: () => (month = null) },
		...monthsOf(year).map((m) => ({ label: MONTHS[m - 1], icon: month === m ? ('check' as const) : undefined, onclick: () => (month = m) }))
	]);

	const period = $derived(periodLabel(year, month));
	const empty = $derived(!!data && !data.total_plays && !data.minutes_listened);
	const time = $derived(listeningTime(data?.minutes_listened ?? 0));
	const top = $derived(data?.top_artists[0] ?? null);
	const topPal = usePalette(() => top?.cover_id);
	const from = $derived({ kind: 'home' as const, title: `Wrapped ${period}`, href: '/wrapped' });

	const artistRows = $derived<RankItem[]>(
		(data?.top_artists.slice(1) ?? []).map((a) => ({ key: a.id, title: a.name, subtitle: `${fmtCount(a.plays)} ${a.plays === 1 ? 'play' : 'plays'}`, coverId: a.cover_id, href: `/artist/${a.id}`, value: `${fmtCount(a.minutes)} min` }))
	);
	const songRows = $derived<RankItem[]>(
		(data?.top_tracks ?? []).map((t, i) => ({
			key: t.track.id,
			title: t.track.title,
			subtitle: t.track.artist,
			coverId: t.track.cover_id,
			value: `${fmtCount(t.plays)} ${t.plays === 1 ? 'play' : 'plays'}`,
			active: playback.current?.id === t.track.id,
			onclick: () =>
				void playback.playTracks(
					data!.top_tracks.map((x) => x.track),
					i,
					false,
					from
				)
		}))
	);
	function playTop() {
		if (!data?.top_tracks.length) return;
		void playback.playTracks(data.top_tracks.map((x) => x.track), 0, false, from);
	}
</script>

<svelte:head><title>Wrapped {period} · Mesic</title></svelte:head>

<div class="relative">
	<div class="glow pointer-events-none absolute -top-24 h-[420px] {ui.wide ? '-inset-x-8' : '-inset-x-4'}" aria-hidden="true"></div>

	<header class="relative pb-8 {ui.wide ? 'pt-10' : 'pt-6'}">
		<p class="eyebrow text-accent-strong">Your Wrapped</p>
		<h1 class="hero-title mt-2">{period}</h1>
		<div class="mt-5 flex items-center gap-2 {ui.wide ? 'flex-wrap' : '-mx-4 overflow-x-auto px-4 pb-1 [scrollbar-width:none]'}" role="group" aria-label="Period">
			{#each years as y (y)}
				<button type="button" class="chip shrink-0 px-4" aria-pressed={year === y} onclick={() => setYear(y)}>{y}</button>
			{/each}
			<span class="mx-1 h-6 w-px shrink-0 bg-line" aria-hidden="true"></span>
			<button bind:this={monthBtn} type="button" class="chip shrink-0 gap-1.5 pr-3" aria-haspopup="menu" aria-expanded={monthOpen} aria-pressed={month !== null} onclick={() => (monthOpen = !monthOpen)}>
				{month ? MONTHS[month - 1] : 'Whole year'}<Icon name="chevron-down" size={18} />
			</button>
			<Menu items={monthItems} bind:open={monthOpen} anchor={monthBtn ?? null} label="Month" title="Month" />
		</div>
	</header>

	{#if error}
		<EmptyState icon="error" title="Couldn’t load your Wrapped" body={error}>
			{#snippet action()}<button class="btn btn-secondary" onclick={() => retry++}><Icon name="refresh" size={18} />Try again</button>{/snippet}
		</EmptyState>
	{:else if !data}
		<div class="grid gap-4 {ui.wide ? 'grid-cols-[minmax(0,1.35fr)_minmax(0,1fr)]' : 'grid-cols-1'}" aria-busy="true" aria-label="Loading">
			<div class="skeleton h-72 rounded-xl"></div>
			<div class="grid grid-cols-2 gap-4">{#each { length: 4 } as _, i (i)}<div class="skeleton h-32 rounded-lg"></div>{/each}</div>
		</div>
	{:else if empty}
		<EmptyState icon="wrapped" title="No listening in this period yet." body="Play some music and your {period} story fills in here.">
			{#snippet action()}<a href="/search" class="btn btn-primary"><Icon name="search" size={18} />Find something to play</a>{/snippet}
		</EmptyState>
	{:else}
		<div class="relative flex flex-col gap-10 pb-10 transition-opacity duration-200 {loading ? 'opacity-50' : ''}" aria-busy={loading}>
			<!-- The big number and the stat tiles -->
			<div class="grid gap-4 {ui.wide ? 'grid-cols-[minmax(0,1.35fr)_minmax(0,1fr)]' : 'grid-cols-1'}">
				<section class="minutes relative overflow-hidden rounded-xl p-7 text-white shadow-art {ui.wide ? 'min-h-80' : ''}" aria-label="Listening time">
					<span class="pointer-events-none absolute -top-24 -right-20 h-72 w-72 rounded-full" style="background: rgb(255 255 255 / 0.1)" aria-hidden="true"></span>
					<span class="pointer-events-none absolute -bottom-28 -left-16 h-60 w-60 rounded-full bg-black/12" aria-hidden="true"></span>
					<div class="relative flex h-full flex-col justify-end">
						<p class="text-overline tracking-[1.4px] text-white/80 uppercase">You listened for</p>
						<p class="mt-2 text-[72px] leading-none font-black tracking-[-3px] tabular-nums">{time.value}</p>
						<p class="text-[28px] leading-tight font-extrabold tracking-[-0.7px] text-white/90">{time.unit} of music</p>
						<p class="mt-4 max-w-md text-title text-white/90">{minutesQuip(data.minutes_listened)}</p>
					</div>
				</section>
				<div class="grid grid-cols-2 gap-4">
					<StatTile icon="play" value={fmtCount(data.total_plays)} label={data.total_plays === 1 ? 'play' : 'plays'} />
					<StatTile icon="history" value={fmtCount(data.days_active)} label={data.days_active === 1 ? 'day with music' : 'days with music'} />
					<StatTile icon="music-note" value={fmtCount(data.distinct_tracks)} label={data.distinct_tracks === 1 ? 'song' : 'different songs'} />
					<StatTile icon="person" value={fmtCount(data.distinct_artists)} label={data.distinct_artists === 1 ? 'artist' : 'artists'} />
				</div>
			</div>

			<div class="grid gap-10 {ui.wider ? 'grid-cols-2' : 'grid-cols-1'}">
				{#if top}
					<section aria-labelledby="w-artists">
						<h2 id="w-artists" class="mb-4 flex min-h-9 items-center text-title-lg">Top artists</h2>
						<a href="/artist/{top.id}" class="group relative flex items-center gap-5 overflow-hidden rounded-lg p-5 {ui.wide ? '' : 'flex-col text-center'}" style="{topPal.vars}; background: linear-gradient(135deg, var(--pal-backdrop), var(--pal-deep))">
							<span class="pointer-events-none absolute -top-12 -right-12 h-44 w-44 rounded-full opacity-35 blur-2xl" style="background: var(--pal-glow)" aria-hidden="true"></span>
							<Cover id={top.cover_id} size={300} radius="full" class="relative h-32 w-32 shrink-0 shadow-art transition-transform duration-300 group-hover:scale-[1.03]" />
							<span class="relative min-w-0">
								<span class="flex items-center gap-2 text-overline tracking-[1.4px] uppercase {ui.wide ? '' : 'justify-center'}"><span class="rounded-full bg-accent px-2 py-0.5 text-on-accent">#1</span>Top artist</span>
								<span class="mt-2 block truncate text-headline">{top.name}</span>
								<span class="mt-1 block text-body-sm text-fg-2">{fmtCount(top.minutes)} min · {fmtCount(top.plays)} {top.plays === 1 ? 'play' : 'plays'}</span>
							</span>
						</a>
						{#if artistRows.length}<div class="mt-3"><RankList items={artistRows} start={2} round label="Top artists" /></div>{/if}
					</section>
				{/if}
				{#if songRows.length}
					<section aria-labelledby="w-songs">
						<div class="mb-4 flex min-h-9 items-center justify-between gap-3">
							<h2 id="w-songs" class="text-title-lg">Top songs</h2>
							<button type="button" class="btn btn-secondary h-9 px-4" onclick={playTop}><Icon name="play" size={18} />Play all</button>
						</div>
						<RankList items={songRows} label="Top songs" />
					</section>
				{/if}
			</div>

			{#if data.top_genres.length}
				<section aria-labelledby="w-genres" class="rounded-xl border border-line bg-surface p-6">
					<h2 id="w-genres" class="mb-5 text-title-lg">Top genres</h2>
					<GenreBars genres={data.top_genres} />
				</section>
			{/if}
		</div>
	{/if}
</div>

<style>
	.glow {
		background:
			radial-gradient(60% 70% at 15% 0%, color-mix(in srgb, #d42a6c 30%, transparent), transparent 70%),
			radial-gradient(50% 60% at 70% 0%, color-mix(in srgb, #6b2bd9 22%, transparent), transparent 70%);
	}
	.minutes {
		background: var(--grad-signature);
	}
</style>
