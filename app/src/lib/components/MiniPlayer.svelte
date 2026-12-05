<script lang="ts">
	import { playback } from '$lib/playback.svelte';
	import { connect } from '$lib/connect.svelte';
	import { ui } from '$lib/ui.svelte';
	import Cover from './Cover.svelte';
	import Icon from './Icon.svelte';
	import { isTauri } from '$lib/platform';
	const t = $derived(playback.current);
</script>

{#if t}
	<div class="relative bg-neutral-900">
		<div class="absolute top-0 left-0 h-0.5 bg-lime-400" style="width: {t.duration_ms ? Math.min(100, (playback.pos / t.duration_ms) * 100) : 0}%"></div>
		<div class="flex items-center gap-3 px-3 py-2">
			<a href="/now" class="flex min-w-0 flex-1 items-center gap-3" aria-label="Open now playing">
				<Cover id={t.cover_id} size={96} class="h-10 w-10 shrink-0" />
				<div class="min-w-0">
					<div class="truncate text-sm">{t.title}</div>
					<div class="truncate text-xs text-neutral-400">{t.artist}</div>
				</div>
			</a>
			{#if isTauri}<button onclick={() => (ui.devicePicker = true)} aria-label="Devices" class="p-2 {connect.isRemote ? 'text-lime-400' : 'text-neutral-400'}"><Icon name="devices" size={20} /></button>{/if}
			<button onclick={() => playback.toggle()} aria-label={playback.isPlaying ? 'Pause' : 'Play'} class="p-2"><Icon name={playback.isPlaying ? 'pause' : 'play'} /></button>
			<button onclick={() => playback.next()} aria-label="Next track" class="p-2"><Icon name="next" /></button>
		</div>
		{#if playback.remote}
			<a href={playback.remote.label.startsWith('Group') ? '/group' : '/now'} class="block bg-lime-400/10 px-3 py-0.5 text-xs text-lime-300">{playback.remote.label}</a>
		{/if}
	</div>
{/if}
