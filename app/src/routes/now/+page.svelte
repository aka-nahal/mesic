<script lang="ts">
	// Deep link to the player (/now): show Home behind the player sheet and open it as a
	// history entry of its own, so Back (browser, Android) closes the sheet.
	// The player itself lives in $lib/components/PlayerSheet.svelte, rendered by the root layout.
	import { onMount } from 'svelte';
	import { goto } from '$app/navigation';
	import { openSheet } from '$lib/ui.svelte';

	onMount(() => {
		void goto('/', { replaceState: true }).then(() => openSheet());
	});
</script>
