<script lang="ts">
	import { playback } from '$lib/playback.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Cover from '$lib/components/Cover.svelte';

	const ROW = 56;
	let drag = $state<{ from: number; dy: number } | null>(null);
	let startY = 0;

	function down(e: PointerEvent, i: number) {
		(e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
		startY = e.clientY;
		drag = { from: i, dy: 0 };
	}
	const moveDrag = (e: PointerEvent) => drag && (drag.dy = e.clientY - startY);
	function up() {
		if (!drag) return;
		const to = Math.max(0, Math.min(playback.q.items.length - 1, drag.from + Math.round(drag.dy / ROW)));
		if (to !== drag.from) playback.move(drag.from, to);
		drag = null;
	}
</script>

<div class="mt-6 mb-5 flex flex-wrap items-end justify-between gap-3">
	<h1 class="h-display text-4xl lg:text-5xl">Queue</h1>
	<div class="flex gap-1">
		<button onclick={() => playback.toggleShuffle()} aria-label="Shuffle" aria-pressed={playback.shuffle} class="rounded-full p-2.5 transition-colors {playback.shuffle ? 'bg-tint text-sea' : 'text-muted hover:bg-mist'}"><Icon name="shuffle" /></button>
		<button onclick={() => playback.cycleRepeat()} aria-label="Repeat: {playback.q.repeat}" class="flex items-center rounded-full p-2.5 font-bold transition-colors {playback.q.repeat === 'off' ? 'text-muted hover:bg-mist' : 'bg-tint text-sea'}"><Icon name="repeat" />{playback.q.repeat === 'one' ? '1' : ''}</button>
	</div>
</div>

<ul class="relative">
	{#each playback.q.items as it, i (it.key)}
		<li class="flex items-center gap-2 rounded-2xl pr-1 transition-colors {i === playback.q.index ? 'bg-mist' : 'bg-frost hover:bg-mist'} {drag?.from === i ? 'shadow-pink-lg' : ''}" style="height: {ROW}px; {drag?.from === i ? `transform: translateY(${drag.dy}px); position: relative; z-index: 10; opacity: .85` : ''}">
			<button class="touch-none cursor-grab rounded-full p-2 text-muted hover:text-sea" aria-label="Drag to reorder {it.track.title}" onpointerdown={(e) => down(e, i)} onpointermove={moveDrag} onpointerup={up} onpointercancel={up}>
				<Icon name="drag" size={20} />
			</button>
			<button class="flex min-w-0 flex-1 items-center gap-3 rounded-xl text-left" onclick={() => playback.jump(i)} aria-label="Play {it.track.title}">
				<Cover id={it.track.cover_id} size={96} class="h-10 w-10 shrink-0" />
				<span class="min-w-0">
					<span class="block truncate font-semibold {i === playback.q.index ? 'text-pink-text' : ''}">{it.track.title}</span>
					<span class="block truncate text-xs text-muted">{it.track.artist}</span>
				</span>
			</button>
			<button onclick={() => playback.remove(i)} aria-label="Remove {it.track.title} from queue" class="rounded-full p-2 text-muted transition-colors hover:bg-tint hover:text-sea"><Icon name="close" size={20} /></button>
		</li>
	{:else}
		<p class="text-muted">Queue is empty.</p>
	{/each}
</ul>
