<script lang="ts">
	// Wide screens: the full-width player bar under the sidebar and content.
	import { page } from '$app/state';
	import { fmtTime } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { connect } from '$lib/connect.svelte';
	import { group } from '$lib/group.svelte';
	import { openSheet, ui } from '$lib/ui.svelte';
	import { isTauri } from '$lib/platform';
	import Cover from './Cover.svelte';
	import Icon from './Icon.svelte';
	import Stars from './Stars.svelte';
	import WaveSeek from './WaveSeek.svelte';
	const t = $derived(playback.current);
	const sheetOpen = $derived(!!page.state.sheet);
</script>

{#if t}
	<div class="border-t border-line bg-white/85 px-4 pb-[env(safe-area-inset-bottom)] backdrop-blur-md">
		<div class="grid h-24 grid-cols-[minmax(0,1fr)_minmax(0,2fr)_minmax(0,1fr)] items-center gap-6">
			<div class="flex min-w-0 items-center gap-3">
				<button onclick={() => openSheet()} aria-label="Open now playing" class="shrink-0 rounded-2xl">
					<Cover id={t.cover_id} size={160} class="h-16 w-16 rounded-2xl shadow-pink-lg" />
				</button>
				<div class="min-w-0">
					<div class="truncate font-bold">{t.title}</div>
					<a href="/artist/{t.artist_id}" class="block truncate text-sm font-semibold text-pink-text hover:text-sea">{t.artist}</a>
					{#if playback.remote}
						<a href={playback.remote.label.startsWith('Group') ? '/group' : '/now'} onclick={(e) => { if (!playback.remote?.label.startsWith('Group')) { e.preventDefault(); openSheet(); } }} class="block truncate text-xs font-semibold text-pink-text">{playback.remote.label}</a>
					{/if}
				</div>
			</div>

			<div class="flex min-w-0 flex-col items-center">
				<div class="flex items-center gap-2">
					<button onclick={() => playback.toggleShuffle()} aria-label="Shuffle" aria-pressed={playback.shuffle} class="rounded-full p-2 transition-colors {playback.shuffle ? 'bg-tint text-sea' : 'text-muted hover:bg-mist'}"><Icon name="shuffle" size={20} /></button>
					<button onclick={() => playback.prev()} aria-label="Previous track" class="rounded-full p-1.5 transition-colors hover:bg-mist"><Icon name="prev" size={28} /></button>
					<button onclick={() => playback.toggle()} aria-label={playback.isPlaying ? 'Pause' : 'Play'} class="grid h-11 w-11 place-items-center rounded-full bg-primary text-white shadow-pink transition-[background-color,transform] hover:bg-sea active:scale-95"><Icon name={playback.isPlaying ? 'pause' : 'play'} size={26} /></button>
					<button onclick={() => playback.next()} aria-label="Next track" class="rounded-full p-1.5 transition-colors hover:bg-mist"><Icon name="next" size={28} /></button>
					<button onclick={() => playback.cycleRepeat()} aria-label="Repeat: {playback.q.repeat}" class="relative rounded-full p-2 transition-colors {playback.q.repeat === 'off' ? 'text-muted hover:bg-mist' : 'bg-tint text-sea'}">
						<Icon name="repeat" size={20} />{#if playback.q.repeat === 'one'}<span class="absolute -top-0.5 -right-0.5 grid h-4 w-4 place-items-center rounded-full bg-primary text-[10px] font-bold text-white">1</span>{/if}
					</button>
				</div>
				<div class="mt-1 flex w-full max-w-2xl items-center gap-3">
					<span class="w-10 text-right text-xs font-semibold text-muted tabular-nums">{fmtTime(playback.pos)}</span>
					<WaveSeek seed={t.id} pos={playback.pos} duration={t.duration_ms} onseek={(ms) => playback.seek(ms)} height={22} bars={90} times={false} class="flex-1" />
					<span class="w-10 text-xs font-semibold text-muted tabular-nums">{fmtTime(t.duration_ms)}</span>
				</div>
				{#if playback.error}<p class="truncate text-xs font-semibold text-bad" role="alert">{playback.error}</p>{/if}
			</div>

			<div class="flex min-w-0 items-center justify-end gap-1">
				{#if !group.guest && t.id && t.title !== 'Loading…'}<Stars trackId={t.id} />{/if}
				<button onclick={() => openSheet('lyrics')} aria-label="Show lyrics" class="rounded-full p-2 text-muted transition-colors hover:bg-mist hover:text-sea"><Icon name="lyrics" size={20} /></button>
				<button onclick={() => openSheet('queue')} aria-label="Show up next" class="rounded-full p-2 text-muted transition-colors hover:bg-mist hover:text-sea"><Icon name="queue" size={20} /></button>
				{#if isTauri}<button onclick={() => (ui.devicePicker = true)} aria-label="Devices" class="rounded-full p-2 transition-colors hover:bg-mist {connect.isRemote ? 'text-primary' : 'text-muted'}"><Icon name="devices" size={20} /></button>{/if}
				<button onclick={() => openSheet()} aria-label="Expand player" aria-expanded={sheetOpen} class="rounded-full p-2 text-muted transition-colors hover:bg-mist hover:text-sea"><Icon name="up" size={24} /></button>
			</div>
		</div>
	</div>
{/if}
