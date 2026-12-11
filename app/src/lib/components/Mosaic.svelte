<script lang="ts">
	import Cover from './Cover.svelte';
	import Icon from './Icon.svelte';
	// 2x2 mosaic of album covers (mixes, playlists without their own cover); none: the signature gradient.
	let { ids, class: cls = '', size = 300, radius = 'art' }: { ids: string[]; class?: string; size?: number; radius?: 'art-sm' | 'art' | 'art-hero' | 'none' } = $props();
	const four = $derived(ids.slice(0, 4));
	const r = $derived(/(^|\s)rounded/.test(cls) ? '' : `rounded-${radius}`);
</script>

{#if four.length >= 4}
	<div class="grid grid-cols-2 overflow-hidden bg-high {r} {cls}">
		{#each four as id, i (i)}<Cover {id} size={Math.round(size / 2)} radius="none" class="aspect-square" />{/each}
	</div>
{:else if four.length}
	<Cover id={four[0]} {size} class="{r} {cls}" />
{:else}
	<div class="grid place-items-center {r} {cls}" style="background: var(--grad-signature)"><Icon name="sparkle" class="h-[38%] w-[38%] text-white" /></div>
{/if}
