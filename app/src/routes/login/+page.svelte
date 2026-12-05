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

<div class="pointer-events-none fixed inset-0 z-0 overflow-hidden" aria-hidden="true">
	<span class="absolute -top-24 -right-40 h-[28rem] w-[28rem] rounded-full border-[18px] border-tint opacity-70"></span>
	<span class="absolute -bottom-32 -left-28 h-80 w-80 rounded-full bg-tint opacity-60"></span>
	<span class="absolute top-1/3 left-[12%] h-24 w-24 rounded-full bg-peach-2"></span>
</div>

<form onsubmit={submit} class="relative z-10 mx-auto mt-[12vh] flex max-w-sm flex-col gap-4 rounded-[28px] border border-line bg-white/90 p-7 shadow-pink-lg backdrop-blur sm:p-8">
	<div class="mb-2 flex flex-col items-center text-center">
		<svg class="mb-4 h-14 w-14 text-primary drop-shadow-[0_12px_24px_rgba(212,42,108,0.35)]" viewBox="0 0 64 64" aria-hidden="true"><rect width="64" height="64" rx="16" fill="currentColor" /><rect x="15" y="22" width="8" height="24" rx="4" fill="#fff" /><rect x="28" y="12" width="8" height="40" rx="4" fill="#fff" /><rect x="41" y="25" width="8" height="15" rx="4" class="fill-peach" /></svg>
		<h1 class="h-display text-5xl">Mesic</h1>
		<p class="mt-2 text-sm text-muted">Your music, from your own server.</p>
	</div>
	{#if isTauri}
		<label class="flex flex-col gap-1.5 text-sm font-semibold">Server URL
			<input bind:value={server} type="url" required placeholder="https://music.example.com" autocapitalize="off" class="rounded-2xl bg-white px-4 py-2.5 font-normal" />
		</label>
	{/if}
	<label class="flex flex-col gap-1.5 text-sm font-semibold">Username
		<input bind:value={username} required autocomplete="username" autocapitalize="off" class="rounded-2xl bg-white px-4 py-2.5 font-normal" />
	</label>
	<label class="flex flex-col gap-1.5 text-sm font-semibold">Password
		<input bind:value={password} type="password" required autocomplete="current-password" class="rounded-2xl bg-white px-4 py-2.5 font-normal" />
	</label>
	{#if error}<p class="rounded-2xl bg-bad-soft px-4 py-2 text-sm font-semibold text-bad" role="alert">{error}</p>{/if}
	<button disabled={busy} class="mt-2 rounded-full bg-primary py-3 font-bold text-white shadow-pink transition-colors hover:bg-sea disabled:opacity-50">{busy ? 'Signing in…' : 'Sign in'}</button>
</form>
