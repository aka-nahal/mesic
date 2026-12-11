<script lang="ts">
	// "New playlist": name and an optional description (up to 300 characters), then the new
	// playlist opens.
	import { goto } from '$app/navigation';
	import { api } from '$lib/api';
	import { library } from '$lib/library.svelte';
	import { charCount, checkDetails, descriptionCounter, MAX_DESCRIPTION, saveError } from '$lib/playlists';
	import { toast } from '$lib/toast.svelte';
	import Sheet from '../Sheet.svelte';

	let { open, onclose }: { open: boolean; onclose: () => void } = $props();

	let name = $state('');
	let description = $state('');
	let error = $state('');
	let busy = $state(false);
	let tried = $state(false);
	const errors = $derived(checkDetails({ name, description, collaborative: false }));
	const over = $derived(charCount(description) > MAX_DESCRIPTION);

	$effect(() => {
		if (!open) return;
		name = '';
		description = '';
		error = '';
		tried = false;
	});

	async function create(e: SubmitEvent) {
		e.preventDefault();
		tried = true;
		if (errors.name || errors.description || busy) return;
		busy = true;
		error = '';
		try {
			const p = await api.createPlaylist(name.trim(), description.trim() || undefined);
			await library.refreshPlaylists();
			toast(`Created ${p.name}`);
			onclose();
			await goto(`/playlist/${p.id}`);
		} catch (err) {
			error = saveError(err);
		} finally {
			busy = false;
		}
	}
</script>

<Sheet {open} {onclose} title="New playlist" width="sm" initialFocus="#np-name">
	<form id="new-playlist" class="flex flex-col gap-4 px-6" onsubmit={create} novalidate>
		<label class="flex flex-col gap-2">
			<span class="text-label text-fg-2">Name</span>
			<input id="np-name" bind:value={name} class="field {tried && errors.name ? 'field-error' : ''}" placeholder="My playlist" autocomplete="off" maxlength="200" aria-invalid={tried && !!errors.name} aria-describedby={tried && errors.name ? 'np-name-error' : undefined} />
			{#if tried && errors.name}<span id="np-name-error" class="text-body-sm text-bad">{errors.name}</span>{/if}
		</label>
		<label class="flex flex-col gap-2">
			<span class="flex items-baseline justify-between text-label text-fg-2">Description <span class="font-medium {over ? 'text-bad' : 'text-fg-3'}">Optional · {descriptionCounter(description)}</span></span>
			<textarea bind:value={description} rows="3" class="field resize-none {over ? 'field-error' : ''}" placeholder="What's it for?" aria-invalid={over}></textarea>
			{#if over}<span class="text-body-sm text-bad">{errors.description}</span>{/if}
		</label>
		{#if error}<p class="text-body-sm text-bad" role="alert">{error}</p>{/if}
	</form>
	{#snippet footer()}
		<div class="flex justify-end gap-2">
			<button type="button" class="btn btn-secondary" onclick={onclose}>Cancel</button>
			<button type="submit" form="new-playlist" class="btn btn-primary" disabled={busy}>
				{#if busy}<span class="h-4 w-4 animate-spin rounded-full border-2 border-white/30 border-t-white" aria-hidden="true"></span>{/if}Create
			</button>
		</div>
	{/snippet}
</Sheet>
