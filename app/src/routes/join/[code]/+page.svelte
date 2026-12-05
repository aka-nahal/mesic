<script lang="ts">
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { invoke } from '@tauri-apps/api/core';
	import { api } from '$lib/api';
	import { group } from '$lib/group.svelte';
	import { friendlyError, type FriendlyError } from '$lib/errors';
	import { load, save } from '$lib/store';
	import Shell from '$lib/components/onboarding/Shell.svelte';
	import ErrorBox from '$lib/components/onboarding/ErrorBox.svelte';
	import Icon from '$lib/components/Icon.svelte';

	interface Lookup { code: string; mode: 'jam' | 'listen_together'; host: string | null; member_count: number; max_members: number; locked: boolean; full: boolean; guest_join_enabled: boolean }

	const code = $derived((page.params.code ?? '').toUpperCase());
	let signedIn = $state<boolean | null>(null);
	let server = $state(page.url.searchParams.get('server') ?? load('mesic.guest', { server: '', name: '' }).server);
	let name = $state(load('mesic.guest', { server: '', name: '' }).name);
	let info = $state<Lookup | null>(null);
	let lookupError = $state<FriendlyError | null>(null);
	let joinError = $state<FriendlyError | null>(null);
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
		lookupError = null;
		if (!srv || signedIn === null) return;
		const t = setTimeout(() => {
			invoke<Lookup>('group_lookup', { server: srv, code: c })
				.then((l) => (info = l))
				.catch((e) => (lookupError = friendlyError(e, { notFound: 'No session with this code' })));
		}, 300);
		return () => clearTimeout(t);
	});

	async function join(e?: SubmitEvent) {
		e?.preventDefault();
		busy = true;
		joinError = null;
		try {
			if (group.active && group.code !== code) await group.leave();
			if (signedIn) await group.join(code, true);
			else {
				save('mesic.guest', { server: server.trim(), name: name.trim() });
				await group.joinGuest(server.trim(), code, name.trim());
			}
			await goto('/group');
		} catch (err) {
			joinError = friendlyError(err, { notFound: 'No session with this code' });
		} finally {
			busy = false;
		}
	}
	const field = 'w-full rounded-2xl bg-white px-4 py-3 text-base font-normal';
	const signInHref = $derived(`/login?next=${encodeURIComponent(`/join/${code}`)}${server.trim() ? `&server=${encodeURIComponent(server.trim())}` : ''}`);
</script>

<Shell pitch="Listen together: one queue, everyone's picks, in sync.">
	<form onsubmit={join} class="flex flex-1 flex-col">
		<p class="eyebrow flex items-center gap-1.5"><Icon name="group" size={16} />Group session invite</p>
		<h1 class="h-display mt-2 text-4xl sm:text-5xl">Join the session</h1>
		<p class="mt-3 font-mono text-2xl font-black tracking-[0.3em] text-sea" aria-label="Code {code.split('').join(' ')}">{code}</p>

		{#if info}
			<div class="mt-5 flex items-center gap-3 rounded-2xl bg-frost p-4 text-sm">
				<span class="grid h-11 w-11 shrink-0 place-items-center rounded-full bg-gradient-to-br from-hot to-primary text-lg font-black text-white uppercase" aria-hidden="true">{(info.host ?? '?').slice(0, 1)}</span>
				<div class="min-w-0 flex-1">
					<p><b>{info.host ?? 'Someone'}</b> is hosting a {info.mode === 'jam' ? 'Jam' : 'Listen together'} session</p>
					<p class="text-muted">{info.member_count}/{info.max_members} people</p>
				</div>
			</div>
			{#if info.full}<p class="mt-2 text-sm font-semibold text-bad" role="alert">Session is full</p>{:else if info.locked}<p class="mt-2 text-sm font-semibold text-warn" role="alert">The host locked this session</p>{/if}
		{:else if lookupError}
			<div class="mt-5"><ErrorBox error={lookupError} /></div>
		{/if}

		{#if signedIn === false}
			<label for="join-server" class="mt-6 mb-1.5 block text-sm font-bold">Server</label>
			<input id="join-server" bind:value={server} type="url" placeholder="https://music.example.com" autocapitalize="off" spellcheck="false" class={field} />
			{#if info && !info.guest_join_enabled}
				<p class="mt-4 rounded-2xl bg-frost px-4 py-3 text-sm text-muted">This server doesn't allow guests. <a href={signInHref} class="font-bold text-pink-text">Sign in</a> to join.</p>
			{:else}
				<label for="join-name" class="mt-4 mb-1.5 block text-sm font-bold">Your name</label>
				<input id="join-name" bind:value={name} maxlength="32" required autocomplete="nickname" class={field} />
				{#if joinError}<div class="mt-4"><ErrorBox error={joinError} /></div>{/if}
				<div class="mt-auto pt-8">
					<button disabled={busy || !name.trim() || !server.trim() || info?.full} class="pill pill-primary w-full py-3.5 text-lg shadow-pink disabled:opacity-50">{busy ? 'Joining…' : 'Join as guest'}</button>
					<p class="mt-3 text-center text-sm text-muted">Have an account? <a href={signInHref} class="font-bold text-pink-text">Sign in</a></p>
				</div>
			{/if}
		{:else if signedIn}
			{#if joinError}<div class="mt-4"><ErrorBox error={joinError} /></div>{/if}
			<div class="mt-auto flex flex-col gap-2 pt-8">
				<button disabled={busy || info?.full} class="pill pill-primary w-full py-3.5 text-lg shadow-pink disabled:opacity-50">{busy ? 'Joining…' : 'Join'}</button>
				<a href="/" class="pill pill-ghost py-3">Not now</a>
			</div>
		{/if}
	</form>
</Shell>
