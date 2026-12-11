<script lang="ts">
	// Deep link to the player (/now): show Home behind the player sheet and open it as a
	// history entry of its own, so Back (browser, Android) closes the sheet.
	// /now?fs=1 also offers full screen: browsers only allow it from a tap or a key, hence the toast.
	// The player itself lives in $lib/components/PlayerSheet.svelte, rendered by the root layout.
	import { onMount } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { enterFullscreen } from '$lib/fullscreen.svelte';
	import { toast } from '$lib/toast.svelte';
	import { openSheet } from '$lib/ui.svelte';

	onMount(() => {
		const fs = page.url.searchParams.get('fs') === '1';
		void goto('/', { replaceState: true }).then(() => {
			openSheet();
			if (fs) toast('Tap to go full screen', 'info', 8000, { label: 'Full screen', run: () => enterFullscreen() });
		});
	});
</script>
