<script lang="ts">
	import { goto } from '$app/navigation';
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { initConnect } from '$lib/connect.svelte';
	import { initGroup } from '$lib/group.svelte';
	import { page } from '$app/state';

	let server = $state(''), username = $state(''), password = $state(''), error = $state(''), busy = $state(false);

	async function submit(e: SubmitEvent) {
		e.preventDefault();
		busy = true;
		error = '';
		try {
			await api.login(server, username, password);
			await playback.init();
			initConnect().catch(() => {});
			initGroup().catch(() => {});
			const next = page.url.searchParams.get('next');
			await goto(next?.startsWith('/') && !next.startsWith('//') ? next : '/');
		} catch (err) {
			error = String(err);
		} finally {
			busy = false;
		}
	}
</script>

<form onsubmit={submit} class="mx-auto mt-16 flex max-w-sm flex-col gap-3">
	<h1 class="mb-4 text-3xl font-bold">Mesic</h1>
	<label class="flex flex-col gap-1 text-sm">Server URL
		<input bind:value={server} type="url" required placeholder="https://music.example.com" autocapitalize="off" class="rounded bg-neutral-900 px-3 py-2" />
	</label>
	<label class="flex flex-col gap-1 text-sm">Username
		<input bind:value={username} required autocomplete="username" autocapitalize="off" class="rounded bg-neutral-900 px-3 py-2" />
	</label>
	<label class="flex flex-col gap-1 text-sm">Password
		<input bind:value={password} type="password" required autocomplete="current-password" class="rounded bg-neutral-900 px-3 py-2" />
	</label>
	{#if error}<p class="text-sm text-red-400" role="alert">{error}</p>{/if}
	<button disabled={busy} class="mt-2 rounded-full bg-lime-400 py-2 font-semibold text-black disabled:opacity-50">{busy ? 'Signing in…' : 'Sign in'}</button>
</form>
