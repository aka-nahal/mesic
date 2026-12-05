<script lang="ts">
	import { imageUrl } from '$lib/rest';
	import type { Playlist } from '$lib/types';
	import Cover from './Cover.svelte';
	// The playlist cover endpoint (custom upload or 2x2 mosaic), else the playlist's cover id.
	let { playlist, class: cls = '', bust = 0 }: { playlist: Pick<Playlist, 'id' | 'cover_id'>; class?: string; bust?: number } = $props();
	let src = $state<string | null>(null);
	let tried = $state(false);
	const radius = $derived(/(^|\s)rounded/.test(cls) ? '' : 'rounded-xl');
	$effect(() => {
		src = null;
		tried = false;
		imageUrl(`playlists/${playlist.id}/cover${bust ? `?v=${bust}` : ''}`).then((u) => {
			src = u;
			tried = true;
		});
	});
</script>

{#if src}
	<div class="overflow-hidden bg-mist {radius} {cls}"><img {src} alt="" class="h-full w-full object-cover" /></div>
{:else if tried}
	<Cover id={playlist.cover_id} class={cls} />
{:else}
	<div class="bg-mist {radius} {cls}"></div>
{/if}
