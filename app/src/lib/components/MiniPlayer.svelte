<script lang="ts">
	import { playback } from '$lib/playback.svelte';
	import Cover from './Cover.svelte';
	import Icon from './Icon.svelte';
	const t = $derived(playback.current);
</script>

{#if t}
	<div class="relative flex items-center gap-3 bg-neutral-900 px-3 py-2">
		<div class="absolute top-0 left-0 h-0.5 bg-lime-400" style="width: {Math.min(100, (playback.positionMs / t.duration_ms) * 100)}%"></div>
		<a href="/now" class="flex min-w-0 flex-1 items-center gap-3" aria-label="Open now playing">
			<Cover id={t.cover_id} size={96} class="h-10 w-10 shrink-0" />
			<div class="min-w-0">
				<div class="truncate text-sm">{t.title}</div>
				<div class="truncate text-xs text-neutral-400">{t.artist}</div>
			</div>
		</a>
		<button onclick={() => playback.toggle()} aria-label={playback.playing ? 'Pause' : 'Play'} class="p-2"><Icon name={playback.playing ? 'pause' : 'play'} /></button>
		<button onclick={() => playback.next()} aria-label="Next track" class="p-2"><Icon name="next" /></button>
	</div>
{/if}
