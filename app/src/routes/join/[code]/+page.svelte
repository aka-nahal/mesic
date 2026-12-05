<script lang="ts">
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { invoke } from '@tauri-apps/api/core';
	import { api } from '$lib/api';
	import { group } from '$lib/group.svelte';
	import { errorText, toastError } from '$lib/toast.svelte';
	import { load, save } from '$lib/store';
	import Icon from '$lib/components/Icon.svelte';

	interface Lookup { code: string; mode: 'jam' | 'listen_together'; host: string | null; member_count: number; max_members: number; locked: boolean; full: boolean; guest_join_enabled: boolean }

	const code = $derived((page.params.code ?? '').toUpperCase());
	let signedIn = $state<boolean | null>(null);
	let server = $state(page.url.searchParams.get('server') ?? load('mesic.guest', { server: '', name: '' }).server);
	let name = $state(load('mesic.guest', { server: '', name: '' }).name);
	let info = $state<Lookup | null>(null);
	let lookupError = $state('');
	let busy = $state(false);

	$effect(() => {
		api.session().then((s) => {
			signedIn = !!s;
			if (s) server = s.server;
		});
	});
	$effect(() => {
		const srv = server.trim(), c = code;
		info = null;
		lookupError = '';
		if (!srv || signedIn === null) return;
		const t = setTimeout(() => {
			invoke<Lookup>('group_lookup', { server: srv, code: c })
				.then((l) => (info = l))
				.catch((e) => (lookupError = errorText(e) === 'Not found' ? 'No session with this code' : errorText(e)));
		}, 300);
		return () => clearTimeout(t);
	});

	async function join() {
		busy = true;
		try {
			if (group.active && group.code !== code) await group.leave();
			if (signedIn) await group.join(code, true);
			else {
				save('mesic.guest', { server: server.trim(), name: name.trim() });
				await group.joinGuest(server.trim(), code, name.trim());
			}
			await goto('/group');
		} catch (e) {
			toastError(e);
		} finally {
			busy = false;
		}
	}
</script>

<div class="mx-auto mt-10 flex max-w-sm flex-col gap-4">
	<div class="text-center">
		<Icon name="group" size={40} class="mx-auto text-pink-text" />
		<h1 class="h-display mt-2 text-4xl">Join group session</h1>
		<p class="font-mono text-xl tracking-[0.3em] text-muted">{code}</p>
	</div>

	{#if info}
		<div class="rounded-card bg-white p-4 text-center text-sm shadow-pink">
			<p><b>{info.host ?? 'Someone'}</b> is hosting a {info.mode === 'jam' ? 'Jam' : 'Listen together'} session</p>
			<p class="text-muted">{info.member_count}/{info.max_members} people</p>
			{#if info.full}<p class="mt-2 text-bad" role="alert">Session is full</p>{:else if info.locked}<p class="mt-2 text-warn" role="alert">The host locked this session</p>{/if}
		</div>
	{:else if lookupError}
		<p class="text-center text-sm text-bad" role="alert">{lookupError}</p>
	{/if}

	{#if signedIn === false}
		<label class="flex flex-col gap-1 text-sm">Server
			<input bind:value={server} type="url" placeholder="https://music.example.com" autocapitalize="off" class="rounded-xl bg-white px-3 py-2" />
		</label>
		{#if info && !info.guest_join_enabled}
			<p class="text-sm text-muted">This server doesn't allow guests. <a href="/login?next=/join/{code}" class="text-pink-text">Sign in</a> to join.</p>
		{:else}
			<label class="flex flex-col gap-1 text-sm">Your name
				<input bind:value={name} maxlength="32" required autocomplete="nickname" class="rounded-xl bg-white px-3 py-2" />
			</label>
			<button onclick={join} disabled={busy || !name.trim() || !server.trim() || info?.full} class="rounded-full bg-primary py-3 font-semibold text-white disabled:opacity-50 transition-colors hover:bg-sea">{busy ? 'Joining…' : 'Join as guest'}</button>
			<p class="text-center text-xs text-muted">Have an account? <a href="/login?next=/join/{code}" class="text-pink-text">Sign in</a></p>
		{/if}
	{:else if signedIn}
		<button onclick={join} disabled={busy || info?.full} class="rounded-full bg-primary py-3 font-semibold text-white disabled:opacity-50 transition-colors hover:bg-sea">{busy ? 'Joining…' : 'Join'}</button>
		<a href="/" class="text-center text-sm text-muted">Not now</a>
	{/if}
</div>
