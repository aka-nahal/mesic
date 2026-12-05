<script lang="ts">
	import { api } from '$lib/api';
	import { page } from '$app/state';
	import { isTauri } from '$lib/platform';
	import { errorText } from '$lib/toast.svelte';

	let server = $state(''), username = $state(''), password = $state(''), error = $state(''), busy = $state(false);

	async function submit(e: SubmitEvent) {
		e.preventDefault();
		busy = true;
		error = '';
		try {
			await api.login(server, username, password);
			const next = page.url.searchParams.get('next');
			// Full reload so the root layout starts every service for the new session.
			location.replace(next?.startsWith('/') && !next.startsWith('//') ? next : '/');
		} catch (err) {
			error = errorText(err);
		} finally {
			busy = false;
		}
	}
</script>

<form onsubmit={submit} class="mx-auto mt-16 flex max-w-sm flex-col gap-3">
	<h1 class="mb-4 text-3xl font-bold">Mesic</h1>
	{#if isTauri}
		<label class="flex flex-col gap-1 text-sm">Server URL
			<input bind:value={server} type="url" required placeholder="https://music.example.com" autocapitalize="off" class="rounded bg-neutral-900 px-3 py-2" />
		</label>
	{/if}
	<label class="flex flex-col gap-1 text-sm">Username
		<input bind:value={username} required autocomplete="username" autocapitalize="off" class="rounded bg-neutral-900 px-3 py-2" />
	</label>
	<label class="flex flex-col gap-1 text-sm">Password
		<input bind:value={password} type="password" required autocomplete="current-password" class="rounded bg-neutral-900 px-3 py-2" />
	</label>
	{#if error}<p class="text-sm text-red-400" role="alert">{error}</p>{/if}
	<button disabled={busy} class="mt-2 rounded-full bg-lime-400 py-2 font-semibold text-black disabled:opacity-50">{busy ? 'Signing in…' : 'Sign in'}</button>
</form>
