<script lang="ts">
	import { playback } from '$lib/playback.svelte';
	import Icon from '$lib/components/Icon.svelte';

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

<div class="my-4 flex items-center justify-between">
	<h1 class="text-2xl font-bold">Queue</h1>
	<div class="flex gap-1">
		<button onclick={() => playback.toggleShuffle()} aria-label="Shuffle" aria-pressed={playback.shuffle} class="p-2 {playback.shuffle ? 'text-lime-400' : 'text-neutral-400'}"><Icon name="shuffle" /></button>
		<button onclick={() => playback.cycleRepeat()} aria-label="Repeat: {playback.q.repeat}" class="p-2 {playback.q.repeat === 'off' ? 'text-neutral-400' : 'text-lime-400'}"><Icon name="repeat" />{playback.q.repeat === 'one' ? '1' : ''}</button>
	</div>
</div>

<ul class="relative">
	{#each playback.q.items as it, i (it.key)}
		<li class="flex items-center gap-2 bg-neutral-950" style="height: {ROW}px; {drag?.from === i ? `transform: translateY(${drag.dy}px); position: relative; z-index: 10; opacity: .85` : ''}">
			<button class="touch-none cursor-grab p-2 text-neutral-500" aria-label="Drag to reorder {it.track.title}" onpointerdown={(e) => down(e, i)} onpointermove={moveDrag} onpointerup={up} onpointercancel={up}>
				<Icon name="drag" size={20} />
			</button>
			<button class="min-w-0 flex-1 text-left" onclick={() => playback.jump(i)} aria-label="Play {it.track.title}">
				<div class="truncate {i === playback.q.index ? 'text-lime-400' : ''}">{it.track.title}</div>
				<div class="truncate text-xs text-neutral-400">{it.track.artist}</div>
			</button>
			<button onclick={() => playback.remove(i)} aria-label="Remove {it.track.title} from queue" class="p-2 text-neutral-500"><Icon name="close" size={20} /></button>
		</li>
	{:else}
		<p class="text-neutral-400">Queue is empty.</p>
	{/each}
</ul>
