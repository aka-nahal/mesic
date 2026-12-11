<script lang="ts">
	// A titled horizontal row (tiles, cards): "Show all" link, arrow buttons on desktop, snap scrolling.
	import type { Snippet } from 'svelte';
	import { ui } from '$lib/ui.svelte';
	import Icon from './Icon.svelte';
	let { title, overline, href, children, class: cls = '' }: { title: string; overline?: string; href?: string; children: Snippet; class?: string } = $props();
	let row = $state<HTMLElement>();
	let atStart = $state(true);
	let atEnd = $state(true);
	function update() {
		if (!row) return;
		atStart = row.scrollLeft <= 2;
		atEnd = row.scrollLeft + row.clientWidth >= row.scrollWidth - 2;
	}
	$effect(() => {
		if (!row) return;
		update();
		const ro = new ResizeObserver(update);
		ro.observe(row);
		return () => ro.disconnect();
	});
	const by = (dir: number) => row?.scrollBy({ left: dir * row.clientWidth * 0.8, behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
</script>

<section class={cls}>
	<div class="mb-4 flex items-end gap-3">
		<div class="min-w-0 flex-1">
			{#if overline}<p class="eyebrow mb-1">{overline}</p>{/if}
			<h2 class="truncate text-title-lg">{title}</h2>
		</div>
		{#if href}<a {href} class="hit shrink-0 text-label text-fg-2 hover:text-fg hover:underline">Show all</a>{/if}
		{#if ui.wide}
			<button type="button" class="icon-btn h-8 w-8 bg-fg/6" onclick={() => by(-1)} disabled={atStart} aria-label="Scroll {title} back"><Icon name="chevron-left" size={20} /></button>
			<button type="button" class="icon-btn h-8 w-8 bg-fg/6" onclick={() => by(1)} disabled={atEnd} aria-label="Scroll {title} forward"><Icon name="chevron-right" size={20} /></button>
		{/if}
	</div>
	<div bind:this={row} onscroll={update} class="shelf-row -mx-4 flex snap-x snap-proximity gap-4 overflow-x-auto px-4 pb-2 desk:-mx-8 desk:px-8">
		{@render children()}
	</div>
</section>

<style>
	.shelf-row {
		scrollbar-width: none;
		scroll-padding-inline: 16px;
	}
	.shelf-row::-webkit-scrollbar {
		display: none;
	}
	.shelf-row > :global(*) {
		scroll-snap-align: start;
	}
	@media (min-width: 900px) {
		.shelf-row {
			scroll-padding-inline: 32px;
		}
	}
</style>
