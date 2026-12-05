<script lang="ts">
	import { collectionState } from '$lib/dl';
	import { downloads } from '$lib/downloads.svelte';
	import type { Track } from '$lib/types';
	import Icon from './Icon.svelte';
	import { ask } from '$lib/confirm.svelte';

	let { tracks }: { tracks: Track[] } = $props();
	const ids = $derived(tracks.map((t) => t.id));
	const status = $derived(collectionState(ids, downloads.byId));
	const doneCount = $derived(ids.filter((id) => downloads.isDone(id)).length);

	async function click() {
		if (status === 'done' || status === 'active') {
			const done = status === 'done';
			const ok = await ask(done ? { title: 'Remove these downloads?', message: 'They stop playing offline; you can download them again.', confirm: 'Remove', danger: true } : { title: 'Cancel these downloads?', confirm: 'Cancel downloads', cancel: 'Keep downloading' });
			if (ok) void downloads.remove(ids);
		} else void downloads.add(tracks);
	}
</script>

<button onclick={click} aria-pressed={status === 'done'} class="flex items-center gap-1 rounded-full px-4 py-2 text-sm font-semibold transition-colors {status === 'done' ? 'bg-tint text-sea' : 'bg-mist text-pink-text hover:bg-tint'}">
	<Icon name="download" size={18} />
	{#if status === 'done'}Downloaded{:else if status === 'active'}Downloading {doneCount}/{ids.length}{:else}Download{/if}
</button>
