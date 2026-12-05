<script lang="ts">
	import type { FriendlyError } from '$lib/errors';
	let { error }: { error: FriendlyError } = $props();
</script>

<div class="rounded-2xl bg-bad-soft px-4 py-3 text-sm text-bad" role="alert">
	<p class="font-bold">{error.title}</p>
	{#if error.details}
		<details class="mt-1">
			<summary class="cursor-pointer text-xs font-semibold opacity-80">Details</summary>
			<p class="mt-1 font-mono text-xs break-words opacity-90">{error.details}</p>
		</details>
	{/if}
</div>
