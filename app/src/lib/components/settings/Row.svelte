<script lang="ts">
	// One settings row: label and hint on the left, the control on the right (stacks when narrow).
	import type { Snippet } from 'svelte';
	let { label, hint, for: forId, children, stack = false }: { label: string; hint?: string; for?: string; children?: Snippet; stack?: boolean } = $props();
</script>

<div class="flex gap-3 px-5 py-4 {stack ? 'flex-col' : 'flex-wrap items-center justify-between'}">
	<div class="min-w-0 flex-1">
		{#if forId}<label for={forId} class="block font-bold">{label}</label>{:else}<span class="block font-bold">{label}</span>{/if}
		{#if hint}<span class="block text-sm text-muted">{hint}</span>{/if}
	</div>
	{@render children?.()}
</div>
