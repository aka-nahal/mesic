<script lang="ts">
	// Now playing plus what follows in the queue (Now Playing's Up next tab, the stage's panel).
	import { playback } from '$lib/playback.svelte';
	import Cover from './Cover.svelte';
	import EqBars from './EqBars.svelte';
	import Icon from './Icon.svelte';

	let { limit = 100, compact = false, class: cls = '' }: { limit?: number; compact?: boolean; class?: string } = $props();
	const t = $derived(playback.current);
	const upcoming = $derived(
		playback.q.items
			.map((it, i) => ({ it, i }))
			.slice(playback.q.index + 1, playback.q.index + 1 + limit)
	);
	const fromTitle = $derived(playback.from?.title);
</script>

<div class={cls}>
	{#if t}
		<p class="eyebrow mb-2">Now playing</p>
		<div class="flex items-center gap-3 rounded-sm py-1">
			<Cover id={t.cover_id} size={96} radius="art-sm" class="{compact ? 'h-11 w-11' : 'h-12 w-12'} shrink-0" />
			<span class="min-w-0 flex-1">
				<span class="block truncate text-body-strong text-accent-strong">{t.title}</span>
				<span class="block truncate text-body-sm text-fg-2">{t.artist}</span>
			</span>
			<EqBars playing={playback.playing} class="mr-2" />
		</div>
	{/if}
	<p class="eyebrow mt-5 mb-2">{fromTitle ? `Next from ${fromTitle}` : 'Next up'}</p>
	<ol class="flex flex-col">
		{#each upcoming as { it, i } (it.key)}
			<li class="group flex items-center gap-1 rounded-sm transition-colors hover:bg-fg/6">
				<button type="button" class="flex min-w-0 flex-1 items-center gap-3 rounded-sm py-1.5 pl-1 text-left" onclick={() => playback.jump(i)} aria-label="Play {it.track.title}">
					<Cover id={it.track.cover_id} size={96} radius="art-sm" class="h-11 w-11 shrink-0" />
					<span class="min-w-0 flex-1">
						<span class="block truncate text-body-strong">{it.track.title}</span>
						<span class="block truncate text-body-sm text-fg-2">{it.track.artist}</span>
					</span>
				</button>
				{#if !compact}
					<button type="button" onclick={() => playback.remove(i)} aria-label="Remove {it.track.title} from the queue" class="icon-btn icon-btn-sm opacity-0 group-hover:opacity-100 focus-visible:opacity-100 pointer-coarse:opacity-100"><Icon name="close" size={18} /></button>
				{/if}
			</li>
		{:else}
			<li class="py-4 text-body-sm text-fg-2">Nothing up next.</li>
		{/each}
	</ol>
	{#if !compact}<a href="/queue" class="btn btn-ghost mt-4 h-9 px-4 text-[13px]">Open queue</a>{/if}
</div>
