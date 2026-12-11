<script lang="ts">
	// "Add to playlist" sheet (one instance in the layout; open it with addToPlaylist(tracks)).
	// "New playlist" first, then your playlists; adding toasts and refreshes the sidebar.
	import { api } from '$lib/api';
	import { library } from '$lib/library.svelte';
	import { toast, toastError } from '$lib/toast.svelte';
	import type { Playlist } from '$lib/types';
	import { ui } from '$lib/ui.svelte';
	import Icon from './Icon.svelte';
	import PlaylistCover from './PlaylistCover.svelte';
	import Sheet from './Sheet.svelte';

	const tracks = $derived(ui.addTo ?? []);
	let naming = $state(false);
	let name = $state('');
	let busy = $state(false);
	const own = $derived(library.playlists.filter((p) => !p.smart_rules));

	$effect(() => {
		if (!ui.addTo) return;
		naming = false;
		name = '';
		void library.load();
	});
	const close = () => (ui.addTo = null);

	async function add(p: Playlist) {
		if (busy) return;
		busy = true;
		try {
			await api.playlistAdd(p.id, tracks.map((t) => t.id));
			toast(`Added to ${p.name}`, 'success');
			close();
			void library.refreshPlaylists();
		} catch (e) {
			toastError(e);
		} finally {
			busy = false;
		}
	}
	async function create(e: SubmitEvent) {
		e.preventDefault();
		const n = name.trim();
		if (!n || busy) return;
		busy = true;
		try {
			const p = await api.createPlaylist(n);
			busy = false;
			await add(p);
		} catch (err) {
			toastError(err);
			busy = false;
		}
	}
</script>

<Sheet open={!!ui.addTo} onclose={close} title="Add to playlist" width="sm">
	<div class="flex flex-col px-3">
		{#if naming}
			<form class="flex items-center gap-2 px-3 pb-3" onsubmit={create}>
				<!-- svelte-ignore a11y_autofocus -->
				<input class="field" bind:value={name} placeholder="Playlist name" aria-label="Playlist name" maxlength="100" autofocus />
				<button class="btn btn-primary" disabled={!name.trim() || busy}>Create</button>
			</form>
		{:else}
			<button type="button" class="flex h-14 items-center gap-3 rounded-sm px-3 text-left hover:bg-fg/6" onclick={() => (naming = true)}>
				<span class="grid h-10 w-10 place-items-center rounded-art-sm bg-high"><Icon name="add" /></span>
				<span class="text-body-strong">New playlist</span>
			</button>
		{/if}
		{#each own as p (p.id)}
			<button type="button" class="flex h-14 items-center gap-3 rounded-sm px-3 text-left hover:bg-fg/6 disabled:opacity-50" disabled={busy} onclick={() => add(p)}>
				<PlaylistCover playlist={p} radius="art-sm" class="h-10 w-10 shrink-0" />
				<span class="min-w-0 flex-1">
					<span class="block truncate text-body-strong">{p.name}</span>
					<span class="block text-body-sm text-fg-2">{p.track_count} song{p.track_count === 1 ? '' : 's'}</span>
				</span>
			</button>
		{:else}
			{#if library.loaded}<p class="px-3 py-4 text-body-sm text-fg-2">No playlists yet.</p>
			{:else if library.failed}
				<div class="flex items-center gap-3 px-3 py-4">
					<p class="flex-1 text-body-sm text-bad" role="alert">Your playlists didn't load.</p>
					<button type="button" class="btn btn-secondary h-9 px-4" onclick={() => library.load()}><Icon name="refresh" size={18} />Try again</button>
				</div>
			{/if}
		{/each}
	</div>
</Sheet>
