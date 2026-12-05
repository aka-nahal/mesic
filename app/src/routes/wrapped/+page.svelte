<script lang="ts">
	import { wrapped } from '$lib/social';
	import { errorText } from '$lib/toast.svelte';
	import { playback } from '$lib/playback.svelte';
	import type { Wrapped } from '$lib/types';
	import Cover from '$lib/components/Cover.svelte';

	const now = new Date();
	const years = Array.from({ length: 6 }, (_, i) => now.getUTCFullYear() - i);
	const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
	let year = $state(now.getUTCFullYear());
	let month = $state<number | null>(null);
	let data = $state<Wrapped | null>(null);
	let error = $state('');
	let loading = $state(false);

	$effect(() => {
		const y = year, m = month;
		loading = true;
		error = '';
		wrapped(y, m)
			.then((w) => y === year && m === month && (data = w))
			.catch((e) => (error = errorText(e)))
			.finally(() => (loading = false));
	});

	const period = $derived(month ? `${months[month - 1]} ${year}` : `${year}`);
	const maxGenre = $derived(Math.max(1, ...(data?.top_genres.map((g) => g.minutes) ?? [1])));
	const fmt = (n: number) => n.toLocaleString();
</script>

<h1 class="h-display mt-6 mb-5 text-4xl lg:text-5xl">Wrapped</h1>
<div class="mb-4 flex gap-2">
	<label class="sr-only" for="w-year">Year</label>
	<select id="w-year" bind:value={year} class="rounded-xl bg-white px-2 py-1">
		{#each years as y (y)}<option value={y}>{y}</option>{/each}
	</select>
	<label class="sr-only" for="w-month">Month</label>
	<select id="w-month" bind:value={month} class="rounded-xl bg-white px-2 py-1">
		<option value={null}>Whole year</option>
		{#each months as m, i (m)}<option value={i + 1}>{m}</option>{/each}
	</select>
</div>

{#if error}
	<p class="text-bad" role="alert">{error}</p>
{:else if data}
	<div class="space-y-4 transition-opacity {loading ? 'opacity-50' : ''}">
		<section class="relative overflow-hidden rounded-[28px] bg-gradient-to-br from-primary to-sea p-6 text-white shadow-pink-lg">
			<span class="pointer-events-none absolute -top-16 -right-16 h-48 w-48 rounded-full border-[14px] border-white/15" aria-hidden="true"></span>
			<p class="text-sm font-semibold tracking-[0.16em] uppercase">{period}</p>
			<p class="mt-2 text-6xl font-black tracking-[-0.04em]">{fmt(data.minutes_listened)}</p>
			<p class="font-semibold">minutes listened</p>
			<div class="mt-4 grid grid-cols-3 gap-2 text-center text-sm">
				<div><div class="text-2xl font-bold">{fmt(data.total_plays)}</div>plays</div>
				<div><div class="text-2xl font-bold">{fmt(data.distinct_artists)}</div>artists</div>
				<div><div class="text-2xl font-bold">{fmt(data.days_active)}</div>{data.days_active === 1 ? 'day' : 'days'} active</div>
			</div>
		</section>

		{#if data.top_artists.length}
			<section class="rounded-[28px] bg-sea p-5 text-white shadow-pink">
				<h2 class="mb-3 text-xl font-extrabold tracking-tight">Top artists</h2>
				{#if data.top_artists[0]}
					{@const a = data.top_artists[0]}
					<a href="/artist/{a.id}" class="mb-3 flex items-center gap-4">
						<Cover id={a.cover_id} size={300} class="h-24 w-24 shrink-0 rounded-full shadow-lg" />
						<div><div class="text-xs font-semibold uppercase">#1</div><div class="text-2xl font-black tracking-tight">{a.name}</div><div class="text-sm text-white/90">{fmt(a.minutes)} min · {fmt(a.plays)} plays</div></div>
					</a>
				{/if}
				<ol class="space-y-1" start="2">
					{#each data.top_artists.slice(1) as a, i (a.id)}
						<li><a href="/artist/{a.id}" class="flex items-center gap-3"><span class="w-5 text-right text-sm text-white/85">{i + 2}</span><Cover id={a.cover_id} size={96} class="h-9 w-9 rounded-full" /><span class="flex-1 truncate">{a.name}</span><span class="text-xs text-white/90">{fmt(a.minutes)} min</span></a></li>
					{/each}
				</ol>
			</section>
		{/if}

		{#if data.top_tracks.length}
			<section class="rounded-[28px] bg-peach-2 p-5 shadow-pink">
				<h2 class="mb-3 text-xl font-extrabold tracking-tight">Top songs</h2>
				<ol class="space-y-2">
					{#each data.top_tracks as t, i (t.track.id)}
						<li>
							<button class="flex w-full items-center gap-3 text-left" onclick={() => playback.playTracks(data!.top_tracks.map((x) => x.track), i)} aria-label="Play {t.track.title}">
								<span class="w-5 text-right text-sm font-bold text-pink-text">{i + 1}</span>
								<Cover id={t.track.cover_id} size={96} class="h-10 w-10 rounded-xl" />
								<span class="min-w-0 flex-1"><span class="block truncate font-semibold">{t.track.title}</span><span class="block truncate text-xs text-muted">{t.track.artist}</span></span>
								<span class="text-xs text-muted">{fmt(t.plays)}×</span>
							</button>
						</li>
					{/each}
				</ol>
			</section>
		{/if}

		{#if data.top_genres.length}
			<section class="rounded-[28px] bg-white p-5 shadow-pink">
				<h2 class="mb-3 text-xl font-extrabold tracking-tight">Top genres</h2>
				<ul class="space-y-2">
					{#each data.top_genres as g (g.genre)}
						<li>
							<div class="flex justify-between text-sm"><span>{g.genre}</span><span class="text-muted">{fmt(g.minutes)} min</span></div>
							<div class="mt-1 h-2 rounded-full bg-mist"><div class="h-2 rounded-full bg-gradient-to-r from-hot to-primary" style="width: {(g.minutes / maxGenre) * 100}%"></div></div>
						</li>
					{/each}
				</ul>
			</section>
		{/if}

		{#if !data.total_plays && !data.minutes_listened}
			<p class="text-center text-muted">No listening in {period} yet.</p>
		{/if}
	</div>
{:else}
	<p class="text-muted">Loading…</p>
{/if}
