<script lang="ts">
	import { coverUrl } from '$lib/api';
	let { id, size = 300, class: cls = '' }: { id: string | null | undefined; size?: number; class?: string } = $props();
	let src = $state<string | null>(null);
	$effect(() => {
		src = null;
		coverUrl(id, size)?.then((u) => (src = u)).catch(() => {});
	});
</script>

<div class="overflow-hidden rounded bg-neutral-800 {cls}">
	{#if src}<img {src} alt="" class="h-full w-full object-cover" />{/if}
</div>
