<script lang="ts">
	import type { Snippet } from 'svelte';
	let { title, children }: { title?: string; children: Snippet } = $props();
</script>

<section class="mb-6">
	{#if title}<h3 class="eyebrow mb-2 px-1">{title}</h3>{/if}
	<div class="list-card">{@render children()}</div>
</section>
