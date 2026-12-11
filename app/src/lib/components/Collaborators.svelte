<script lang="ts">
	import { addCollaborator, collaborators, removeCollaborator, updatePlaylist } from '$lib/social';
	import { errorText, toast, toastError } from '$lib/toast.svelte';
	import type { Playlist, User } from '$lib/types';
	import Avatar from './Avatar.svelte';
	import Icon from './Icon.svelte';

	// Owner-only: the collaborative switch and who may edit the playlist (shown in a Sheet).
	let { playlist, onchange }: { playlist: Playlist; onchange?: () => void } = $props();
	let users = $state<User[] | null>(null);
	let name = $state('');
	let collaborative = $state(false);
	let error = $state('');
	let busy = $state(false);
	$effect(() => {
		collaborative = playlist.collaborative;
		collaborators(playlist.id)
			.then((u) => (users = u))
			.catch(() => (users = []));
	});

	async function toggle(on: boolean) {
		collaborative = on;
		try {
			await updatePlaylist(playlist.id, { collaborative: on });
			onchange?.();
		} catch (e) {
			collaborative = !on;
			toastError(e);
		}
	}
	async function add(e: SubmitEvent) {
		e.preventDefault();
		const u = name.trim();
		if (!u || busy) return;
		busy = true;
		error = '';
		try {
			await addCollaborator(playlist.id, u);
			name = '';
			users = await collaborators(playlist.id);
			toast(`${u} can now edit this playlist`, 'success');
		} catch (err) {
			error = errorText(err);
		} finally {
			busy = false;
		}
	}
	async function remove(u: User) {
		try {
			await removeCollaborator(playlist.id, u.id);
			users = (users ?? []).filter((x) => x.id !== u.id);
		} catch (e) {
			toastError(e);
		}
	}
</script>

<div class="flex flex-col gap-5">
	<label class="flex cursor-pointer items-center gap-4 rounded-md bg-fg/5 px-4 py-3">
		<span class="min-w-0 flex-1">
			<span class="block text-body-strong">Collaborative<span class="sr-only"> playlist</span></span>
			<span class="block text-body-sm text-fg-2">Collaborators can add, remove and reorder songs.</span>
		</span>
		<input type="checkbox" role="switch" class="switch" checked={collaborative} onchange={(e) => toggle(e.currentTarget.checked)} />
	</label>

	<section aria-labelledby="collab-h">
		<h3 id="collab-h" class="eyebrow mb-2">People who can edit</h3>
		<ul class="flex flex-col">
			<li class="flex h-14 items-center gap-3 px-1">
				<Avatar name={playlist.owner} size={36} />
				<span class="min-w-0 flex-1 truncate text-body-strong">{playlist.owner}</span>
				<span class="tag text-fg-3">Owner</span>
			</li>
			{#if users === null}
				<li class="flex h-14 items-center gap-3 px-1"><span class="skeleton h-9 w-9 rounded-full"></span><span class="skeleton h-3 w-32 rounded-full"></span></li>
			{:else}
				{#each users as u (u.id)}
					<li class="group flex h-14 items-center gap-3 rounded-sm px-1 hover:bg-fg/5">
						<Avatar name={u.username} size={36} />
						<span class="min-w-0 flex-1 truncate text-body-strong">{u.username}</span>
						<button type="button" onclick={() => remove(u)} aria-label="Remove {u.username}" class="icon-btn icon-btn-sm"><Icon name="close" size={18} /></button>
					</li>
				{:else}
					<li class="px-1 py-2 text-body-sm text-fg-2">No collaborators yet. Add someone by their username.</li>
				{/each}
			{/if}
		</ul>
	</section>

	<form onsubmit={add} class="flex flex-col gap-1.5">
		<label class="text-label text-fg-2" for="collab-name">Add by username</label>
		<div class="flex gap-2">
			<input id="collab-name" bind:value={name} oninput={() => (error = '')} placeholder="Username" autocapitalize="off" autocomplete="off" spellcheck="false" class="field min-w-0 flex-1 {error ? 'field-error' : ''}" aria-invalid={!!error} />
			<button disabled={!name.trim() || busy} class="btn btn-secondary"><Icon name="person-add" size={18} />Add</button>
		</div>
		{#if error}<p class="text-caption text-bad" role="alert">{error}</p>{/if}
	</form>
</div>
