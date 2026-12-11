<script lang="ts">
	// A sign-in or setup problem: what happened in plain words, technical details folded away.
	import type { FriendlyError } from '$lib/errors';
	import Icon from '../Icon.svelte';
	let { error }: { error: FriendlyError } = $props();
</script>

<div class="flex gap-3 rounded-md border border-bad/30 bg-bad/10 px-4 py-3 text-bad" role="alert">
	<Icon name="info" size={20} class="mt-px shrink-0" />
	<div class="min-w-0 flex-1">
		<p class="text-body-strong">{error.title}</p>
		{#if error.details}
			<details class="mt-1">
				<summary class="cursor-pointer text-caption font-semibold opacity-80">Details</summary>
				<p class="mt-1 font-mono text-caption break-words text-fg-2">{error.details}</p>
			</details>
		{/if}
	</div>
</div>
