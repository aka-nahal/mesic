<script lang="ts">
	import { coverUrl } from '$lib/api';
	let { id, size = 300, class: cls = '' }: { id: string | null | undefined; size?: number; class?: string } = $props();
	let src = $state<string | null>(null);
	let el = $state<HTMLElement>();
	// Long track lists show a thumbnail per row: only fetch covers that come near the screen.
	let seen = $state(typeof IntersectionObserver === 'undefined');
	$effect(() => {
		if (seen || !el) return;
		const io = new IntersectionObserver((es) => es.some((e) => e.isIntersecting) && (seen = true), { rootMargin: '300px' });
		io.observe(el);
		return () => io.disconnect();
	});
	$effect(() => {
		src = null;
		if (seen) coverUrl(id, size)?.then((u) => (src = u)).catch(() => {});
	});
	// Callers that pass their own radius (rounded-full for artists, rounded-none in mosaics) win.
	const radius = $derived(/(^|\s)rounded/.test(cls) ? '' : 'rounded-xl');
</script>

<div bind:this={el} class="overflow-hidden bg-gradient-to-br from-mist to-tint {radius} {cls}">
	{#if src}<img {src} alt="" class="h-full w-full object-cover" />{/if}
</div>
