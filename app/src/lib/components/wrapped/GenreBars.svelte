<script lang="ts">
	// Top genres as horizontal bars (accent to violet), width by minutes.
	import { onMount } from 'svelte';
	import { barWidths, fmtCount } from '$lib/wrapped';
	import type { WrappedGenre } from '$lib/types';

	let { genres }: { genres: WrappedGenre[] } = $props();
	const widths = $derived(barWidths(genres.map((g) => g.minutes)));
	// Bars grow in once shown.
	let grown = $state(false);
	onMount(() => {
		const id = requestAnimationFrame(() => (grown = true));
		return () => cancelAnimationFrame(id);
	});
</script>

<ul class="flex flex-col gap-4">
	{#each genres as g, i (g.genre)}
		<li>
			<div class="mb-1.5 flex items-baseline justify-between gap-3">
				<span class="truncate text-body-strong">{g.genre}</span>
				<span class="numeric shrink-0">{fmtCount(g.minutes)} min</span>
			</div>
			<div class="h-3 overflow-hidden rounded-full bg-fg/8" role="presentation">
				<div class="bar h-full rounded-full" style="width: {grown ? widths[i] : 0}%; transition-delay: {i * 60}ms; opacity: {1 - i * 0.07}"></div>
			</div>
		</li>
	{/each}
</ul>

<style>
	.bar {
		background: linear-gradient(90deg, var(--m-accent), var(--color-violet));
		transition: width 700ms var(--ease-soft);
	}
	@media (prefers-reduced-motion: reduce) {
		.bar {
			transition: none;
		}
	}
</style>
