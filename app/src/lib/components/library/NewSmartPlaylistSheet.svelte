<script lang="ts">
	// "New smart playlist": a name and the rules; the server keeps it filled from the library.
	import { goto } from '$app/navigation';
	import { rest } from '$lib/rest';
	import { library } from '$lib/library.svelte';
	import { saveError } from '$lib/playlists';
	import { toast } from '$lib/toast.svelte';
	import type { Playlist } from '$lib/types';
	import Sheet from '../Sheet.svelte';
	import SmartRulesEditor from '../SmartRulesEditor.svelte';

	let { open, onclose }: { open: boolean; onclose: () => void } = $props();

	let name = $state('');
	let error = $state('');
	$effect(() => {
		if (!open) return;
		name = '';
		error = '';
	});

	async function create(rules: Record<string, unknown>) {
		error = '';
		try {
			const p = await rest<Playlist>('POST', 'playlists', { name: name.trim() || 'Smart playlist', smart_rules: rules });
			await library.refreshPlaylists();
			toast(`Created ${p?.name ?? 'smart playlist'}`);
			onclose();
			if (p?.id) await goto(`/playlist/${p.id}`);
		} catch (e) {
			error = saveError(e);
		}
	}
</script>

<Sheet {open} {onclose} title="New smart playlist" width="md" initialFocus="#sp-name">
	<div class="flex flex-col gap-5 px-6">
		<p class="-mt-1 text-body text-fg-2">Pick rules and it fills itself from your library, and keeps up as music is added.</p>
		<label class="flex flex-col gap-2">
			<span class="text-label text-fg-2">Name</span>
			<input id="sp-name" bind:value={name} class="field" placeholder="Smart playlist" autocomplete="off" maxlength="200" />
		</label>
		<SmartRulesEditor saveLabel="Create" onsave={create} oncancel={onclose} />
		{#if error}<p class="text-body-sm text-bad" role="alert">{error}</p>{/if}
	</div>
</Sheet>
