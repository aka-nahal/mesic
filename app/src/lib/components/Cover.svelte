<script lang="ts">
	import { acquireCover } from '$lib/api';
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
	// Hold the cached URL while this image shows it (the cache only revokes URLs nobody holds).
	$effect(() => {
		src = null;
		if (!seen) return;
		const lease = acquireCover(id, size);
		if (!lease) return;
		let live = true;
		lease.url.then((u) => live && (src = u)).catch(() => {});
		return () => {
			live = false;
			lease.release();
		};
	});
	// Callers that pass their own radius (rounded-full for artists, rounded-none in mosaics) win.
	const radius = $derived(/(^|\s)rounded/.test(cls) ? '' : 'rounded-xl');
</script>

<div bind:this={el} class="overflow-hidden bg-gradient-to-br from-mist to-tint {radius} {cls}">
	{#if src}<img {src} alt="" class="h-full w-full object-cover" />{/if}
</div>
