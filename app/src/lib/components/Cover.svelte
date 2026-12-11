<script lang="ts">
	// Cover art with a music-note placeholder; fades in once loaded and only loads near the screen.
	import { acquireCover } from '$lib/api';
	import Icon from './Icon.svelte';

	type Radius = 'art-sm' | 'art' | 'art-hero' | 'full' | 'none';
	let {
		id,
		size = 300,
		class: cls = '',
		radius = 'art',
		alt = ''
	}: { id: string | null | undefined; size?: number; class?: string; radius?: Radius; alt?: string } = $props();

	const RADIUS: Record<Radius, string> = { 'art-sm': 'rounded-art-sm', art: 'rounded-art', 'art-hero': 'rounded-art-hero', full: 'rounded-full', none: 'rounded-none' };
	let src = $state<string | null>(null);
	let loaded = $state(false);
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
		loaded = false;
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
	// A caller's own rounded-* class wins over `radius`.
	const r = $derived(/(^|\s)rounded/.test(cls) ? '' : RADIUS[radius]);
</script>

<div bind:this={el} class="relative grid place-items-center overflow-hidden bg-high {r} {cls}">
	{#if !loaded}<Icon name="music-note" class="h-[40%] w-[40%] text-fg-3" />{/if}
	{#if src}
		<img {src} {alt} class="absolute inset-0 h-full w-full object-cover transition-opacity duration-[160ms] {loaded ? 'opacity-100' : 'opacity-0'}" onload={() => (loaded = true)} onerror={() => (src = null)} />
	{/if}
</div>
