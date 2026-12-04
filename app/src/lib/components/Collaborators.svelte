<script lang="ts">
	import { addCollaborator, collaborators, removeCollaborator, updatePlaylist } from '$lib/social';
	import { toastError } from '$lib/toast.svelte';
	import type { Playlist, User } from '$lib/types';
	import Icon from './Icon.svelte';

	// Owner-only: collaborative switch and who may edit the playlist.
	let { playlist, onchange }: { playlist: Playlist; onchange?: () => void } = $props();
	let users = $state<User[]>([]);
	let name = $state('');
	let collaborative = $state(false);
	$effect(() => {
		collaborative = playlist.collaborative;
		collaborators(playlist.id).then((u) => (users = u)).catch(() => {});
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
		if (!u) return;
		try {
			await addCollaborator(playlist.id, u);
			name = '';
			users = await collaborators(playlist.id);
		} catch (err) {
			toastError(err);
		}
	}
	async function remove(u: User) {
		try {
			await removeCollaborator(playlist.id, u.id);
			users = users.filter((x) => x.id !== u.id);
		} catch (e) {
			toastError(e);
		}
	}
</script>

<div class="space-y-2 rounded-xl bg-neutral-900 p-3 text-sm">
	<label class="flex items-center justify-between">Collaborative<span class="sr-only"> playlist</span>
		<input type="checkbox" checked={collaborative} onchange={(e) => toggle(e.currentTarget.checked)} class="h-5 w-5 accent-lime-400" />
	</label>
	<p class="text-xs text-neutral-500">Collaborators can add, remove and reorder songs.</p>
	<ul>
		{#each users as u (u.id)}
			<li class="flex items-center justify-between py-1">{u.username}<button onclick={() => remove(u)} aria-label="Remove {u.username}" class="p-1 text-neutral-500"><Icon name="close" size={16} /></button></li>
		{:else}
			<li class="text-neutral-500">No collaborators yet.</li>
		{/each}
	</ul>
	<form onsubmit={add} class="flex gap-2">
		<label class="sr-only" for="collab-name">Username</label>
		<input id="collab-name" bind:value={name} placeholder="Username" autocapitalize="off" class="min-w-0 flex-1 rounded bg-neutral-800 px-3 py-1.5" />
		<button disabled={!name.trim()} class="rounded-full bg-neutral-700 px-3 disabled:opacity-40">Add</button>
	</form>
</div>
