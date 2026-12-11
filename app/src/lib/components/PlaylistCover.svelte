<script lang="ts">
	import { acquireImage } from '$lib/rest';
	import type { Playlist } from '$lib/types';
	import Icon from './Icon.svelte';
	// The playlist cover endpoint (custom upload or 2x2 mosaic); placeholder: a queue icon on a hue
	// derived from the name. `bust` changes after an upload so the new image loads.
	let {
		playlist,
		class: cls = '',
		bust = 0,
		radius = 'art'
	}: { playlist: Pick<Playlist, 'id' | 'cover_id'> & { name?: string }; class?: string; bust?: number; radius?: 'art-sm' | 'art' | 'art-hero' | 'none' } = $props();
	let src = $state<string | null>(null);
	let tried = $state(false);
	const r = $derived(/(^|\s)rounded/.test(cls) ? '' : `rounded-${radius}`);
	const hue = $derived.by(() => {
		let h = 0;
		for (const c of playlist.name ?? String(playlist.id)) h = (h * 31 + c.charCodeAt(0)) >>> 0;
		return h % 360;
	});
	$effect(() => {
		src = null;
		tried = false;
		const lease = acquireImage(`playlists/${playlist.id}/cover${bust ? `?v=${bust}` : ''}`);
		let live = true;
		lease.url
			.catch(() => null)
			.then((u) => {
				if (!live) return;
				src = u;
				tried = true;
			});
		return () => {
			live = false;
			lease.release();
		};
	});
</script>

{#if src}
	<div class="overflow-hidden bg-high {r} {cls}"><img {src} alt="" class="h-full w-full object-cover" /></div>
{:else}
	<div class="grid place-items-center overflow-hidden {r} {cls}" style="background: linear-gradient(135deg, oklch(0.55 0.14 {hue}), oklch(0.32 0.1 {(hue + 40) % 360}))">
		{#if tried}<Icon name="queue-music" class="h-[40%] w-[40%] text-white/85" />{/if}
	</div>
{/if}
