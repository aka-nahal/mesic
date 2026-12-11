<script lang="ts">
	// "Top songs this month": a numbered chart, two columns on desktop (1–5, 6–10), the top three
	// ranks in accent. "Play all" plays the chart in order.
	import { fmtTime } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import type { PlayFrom, Track } from '$lib/types';
	import { ui } from '$lib/ui.svelte';
	import Cover from '../Cover.svelte';
	import EqBars from '../EqBars.svelte';
	import Icon from '../Icon.svelte';
	import Menu from '../Menu.svelte';
	import { songMenu } from './SongColumns.svelte';

	let { title, overline, tracks, from }: { title: string; overline?: string; tracks: Track[]; from: PlayFrom } = $props();
	const shown = $derived(tracks.slice(0, 10));
	const half = $derived(Math.ceil(shown.length / 2));

	function play(i: number) {
		if (playback.current?.id === shown[i].id) return void playback.toggle();
		void playback.playTracks(shown, i, false, from);
	}
</script>

<section aria-labelledby="chart-title">
	<div class="mb-4 flex items-end gap-3">
		<div class="min-w-0 flex-1">
			{#if overline}<p class="eyebrow mb-1">{overline}</p>{/if}
			<h2 id="chart-title" class="truncate text-title-lg">{title}</h2>
		</div>
		<button type="button" class="btn btn-secondary h-9 px-4 text-[13px]" onclick={() => playback.playTracks(shown, 0, false, from)}><Icon name="play" size={18} />Play all</button>
	</div>
	<ol class="grid gap-x-8 gap-y-1 {ui.wide ? 'grid-flow-col grid-cols-2' : 'grid-cols-1'}" style={ui.wide ? `grid-template-rows: repeat(${half}, auto)` : undefined}>
		{#each shown as t, i (t.id + ':' + i)}
			{@const cur = playback.current?.id === t.id}
			<li class="group flex h-14 items-center gap-1 rounded-sm pr-1 transition-colors hover:bg-fg/6 focus-within:bg-fg/6">
				<button type="button" class="flex h-full min-w-0 flex-1 items-center gap-3 rounded-sm pl-1 text-left" onclick={() => play(i)} aria-label="Play {t.title}, number {i + 1}" aria-current={cur ? 'true' : undefined}>
					<span class="w-8 shrink-0 text-center text-title-lg tabular-nums {i < 3 ? 'text-accent-strong' : 'text-fg-3'}" aria-hidden="true">
						{#if cur}<EqBars playing={playback.playing} size={16} />{:else}{i + 1}{/if}
					</span>
					<Cover id={t.cover_id} size={96} radius="art-sm" class="h-11 w-11 shrink-0" />
					<span class="min-w-0 flex-1">
						<span class="block truncate text-body-strong {cur ? 'text-accent-strong' : ''}">{t.title}</span>
						<span class="block truncate text-body-sm text-fg-2">{t.artist}</span>
					</span>
				</button>
				<span class="numeric w-10 shrink-0 text-right">{fmtTime(t.duration_ms)}</span>
				<Menu items={songMenu(t)} label="More options for {t.title}" title={t.title} triggerClass="icon-btn icon-btn-sm" size={20} />
			</li>
		{/each}
	</ol>
</section>
