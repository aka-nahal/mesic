<script lang="ts">
	// A titled group of settings rows on one card (hairlines between rows), with an optional footnote.
	import type { Snippet } from 'svelte';
	let { title, footer, children }: { title?: string; footer?: string; children: Snippet } = $props();
</script>

<section class="mb-7">
	{#if title}<h3 class="mb-2.5 px-1 text-overline text-fg-2 uppercase">{title}</h3>{/if}
	<div class="list-card desk:bg-raised">{@render children()}</div>
	{#if footer}<p class="mt-2.5 px-1 text-body-sm text-fg-3">{footer}</p>{/if}
</section>
