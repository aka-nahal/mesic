<script lang="ts">
	import Cover from './Cover.svelte';
	// 2x2 mosaic of album covers (mixes, playlists without their own cover).
	let { ids, class: cls = '', size = 300 }: { ids: string[]; class?: string; size?: number } = $props();
	const four = $derived(ids.slice(0, 4));
	const radius = $derived(/(^|\s)rounded/.test(cls) ? '' : 'rounded-xl');
</script>

{#if four.length >= 4}
	<div class="grid grid-cols-2 overflow-hidden bg-mist {radius} {cls}">
		{#each four as id (id)}<Cover {id} size={Math.round(size / 2)} class="aspect-square rounded-none" />{/each}
	</div>
{:else}
	<Cover id={four[0]} {size} class={cls} />
{/if}
