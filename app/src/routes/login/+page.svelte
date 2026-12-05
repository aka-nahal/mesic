<script lang="ts">
	// First run, signed out. The app: Welcome → Server → Sign in; the web player (served by the
	// server itself): Sign in. A new sign-in then goes to the one-time quick setup (/setup).
	import { tick } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { invoke } from '@tauri-apps/api/core';
	import { api } from '$lib/api';
	import { isTauri } from '$lib/platform';
	import { friendlyError, MESSAGES, type FriendlyError } from '$lib/errors';
	import { hostOf, resolveServer, type Probe } from '$lib/serverurl';
	import { settings } from '$lib/settings.svelte';
	import { load, save } from '$lib/store';
	import { safeNext, stepGuard } from '$lib/nav';
	import Shell from '$lib/components/onboarding/Shell.svelte';
	import Art from '$lib/components/onboarding/Art.svelte';
	import ErrorBox from '$lib/components/onboarding/ErrorBox.svelte';
	import Icon from '$lib/components/Icon.svelte';

	type Step = 'welcome' | 'server' | 'signin';
	const nextParam = page.url.searchParams.get('next');
	const next = nextParam ? safeNext(nextParam) : null;
	const remembered = load('mesic.onboarding', { server: '' }).server;
	const given = page.url.searchParams.get('server');

	// An invite (?next=/join/…) or a remembered server skips the welcome.
	let step = $state<Step>(!isTauri ? 'signin' : next || given ? 'server' : 'welcome');
	let serverInput = $state(given ?? remembered);
	let server = $state(''); // the checked address
	let username = $state(''), password = $state('');
	let error = $state<FriendlyError | null>(null);
	let busy = $state(false);

	const order: Step[] = isTauri ? ['welcome', 'server', 'signin'] : ['signin'];
	const total = isTauri ? 5 : 3; // + quick setup and done
	const index = $derived(order.indexOf(step));

	/** Already signed in (an old tab, Back): nothing to do here. */
	$effect(() => {
		api.session().then((s) => s && goto(next ?? '/', { replaceState: true })).catch(() => {});
	});

	let stepAt = 0;
	const guard = (e: MouseEvent) => stepGuard(stepAt, e);
	async function go(s: Step) {
		error = null;
		step = s;
		stepAt = performance.now();
		await tick();
		document.querySelector<HTMLInputElement>('[data-autofocus]')?.focus();
	}
	const back = $derived(index > 0 ? () => void go(order[index - 1]) : undefined);

	/** Asks the address for an invite code that can't exist: any HTTP answer means a server is there. */
	const probe: Probe = async (url) => {
		try {
			await invoke('group_lookup', { server: url, code: 'MESIC0' });
			return 'ok';
		} catch (e) {
			const x = (e ?? {}) as { status?: number | null; code?: string };
			if (typeof x.status === 'number') return 'ok';
			return x.code === 'bad_server' ? 'invalid' : 'unreachable';
		}
	};

	async function checkServer(e: SubmitEvent) {
		e.preventDefault();
		busy = true;
		error = null;
		try {
			const r = await resolveServer(serverInput, probe);
			if (r.ok) {
				server = r.url;
				save('mesic.onboarding', { server: r.url });
				await go('signin');
			} else {
				error = { title: r.reason === 'invalid' ? MESSAGES.url : MESSAGES.network, details: null };
			}
		} finally {
			busy = false;
		}
	}

	async function signIn(e: SubmitEvent) {
		e.preventDefault();
		busy = true;
		error = null;
		try {
			await api.login(server, username.trim(), password);
			const dest = next ?? '/';
			// Full reload so the root layout starts every service for the new session.
			location.replace(settings.onboarded ? dest : `/setup${next ? `?next=${encodeURIComponent(next)}` : ''}`);
		} catch (err) {
			error = friendlyError(err);
			busy = false;
		}
	}
	const field = 'w-full rounded-2xl bg-white px-4 py-3 text-base font-normal';
</script>

<svelte:head><title>Mesic · Sign in</title></svelte:head>

<Shell step={index} {total} {back} pitch={step === 'server' ? 'Mesic talks only to your server. Nothing goes anywhere else.' : 'Your music, streamed from your own server.'}>
	{#if step === 'welcome'}
		<div class="flex flex-1 flex-col">
			<Art class="mx-auto -mt-2 mb-2 w-56 md:hidden" />
			<p class="eyebrow">Welcome to Mesic</p>
			<h1 class="h-display mt-2 text-5xl sm:text-6xl">Your music, your server.</h1>
			<p class="mt-4 text-lg text-muted">Stream the library on your own Mesic server to this computer and your phone. Light on memory, no ads, and nobody else in between.</p>
			<ul class="mt-6 space-y-2 text-sm font-semibold text-ink">
				<li class="flex items-center gap-2"><span class="grid h-7 w-7 place-items-center rounded-full bg-tint text-sea"><Icon name="download" size={16} /></span>Downloads for offline listening</li>
				<li class="flex items-center gap-2"><span class="grid h-7 w-7 place-items-center rounded-full bg-tint text-sea"><Icon name="group" size={16} /></span>Group sessions with friends, in sync</li>
				<li class="flex items-center gap-2"><span class="grid h-7 w-7 place-items-center rounded-full bg-tint text-sea"><Icon name="devices" size={16} /></span>Pick up on another device where you left off</li>
			</ul>
			<div class="mt-auto pt-8">
				<button type="button" onclick={(e) => guard(e) || go('server')} class="pill pill-primary w-full py-3.5 text-lg shadow-pink">Get started</button>
			</div>
		</div>
	{:else if step === 'server'}
		<form onsubmit={checkServer} class="flex flex-1 flex-col" novalidate>
			<p class="eyebrow">Step 1 · Your server</p>
			<h1 class="h-display mt-2 text-4xl sm:text-5xl">Where's your music?</h1>
			<p class="mt-3 text-muted">Enter the address of your Mesic server, the same one you'd open in a browser.</p>
			<label for="ob-server" class="mt-6 mb-1.5 block text-sm font-bold">Server address</label>
			<input id="ob-server" data-autofocus bind:value={serverInput} type="url" inputmode="url" required placeholder="music.example.com" autocapitalize="off" autocomplete="url" spellcheck="false" class={field} aria-describedby="ob-server-hint" />
			<p id="ob-server-hint" class="mt-2 text-xs text-muted">https:// is added if you leave it out (http:// for servers on your home network). Your admin can tell you the address.</p>
			{#if error}<div class="mt-4"><ErrorBox {error} /></div>{/if}
			<div class="mt-auto pt-8">
				<button onclick={guard} disabled={busy || !serverInput.trim()} class="pill pill-primary w-full py-3.5 text-lg shadow-pink disabled:opacity-50">{busy ? 'Checking…' : 'Continue'}</button>
			</div>
		</form>
	{:else}
		<form onsubmit={signIn} class="flex flex-1 flex-col">
			<p class="eyebrow">{isTauri ? 'Step 2 · Sign in' : 'Welcome back'}</p>
			<h1 class="h-display mt-2 text-4xl sm:text-5xl">{isTauri ? 'Sign in' : 'Sign in to Mesic'}</h1>
			{#if isTauri}
				<p class="mt-3 flex min-w-0 items-center gap-x-2 text-muted">
					<span class="inline-flex min-w-0 items-center gap-1 font-semibold text-ink" title={server}><Icon name="server" size={16} class="shrink-0 text-pink-text" /><span class="min-w-0 truncate">{hostOf(server)}</span></span>
					<button type="button" onclick={() => go('server')} class="shrink-0 text-sm font-bold text-pink-text hover:text-sea">Change</button>
				</p>
			{:else}
				<p class="mt-3 text-muted">Your music, from your own server.</p>
			{/if}
			<label for="ob-user" class="mt-6 mb-1.5 block text-sm font-bold">Username</label>
			<input id="ob-user" data-autofocus bind:value={username} required autocomplete="username" autocapitalize="off" spellcheck="false" class={field} />
			<label for="ob-pass" class="mt-4 mb-1.5 block text-sm font-bold">Password</label>
			<input id="ob-pass" bind:value={password} type="password" required autocomplete="current-password" class={field} />
			<p class="mt-3 flex items-start gap-2 rounded-2xl bg-frost px-3 py-2.5 text-xs text-muted"><Icon name="info" size={16} class="mt-px shrink-0 text-pink-text" />No account yet? Ask your server's admin for one; Mesic servers have no public sign-up.</p>
			{#if error}<div class="mt-4"><ErrorBox {error} /></div>{/if}
			<div class="mt-auto pt-8">
				<button onclick={guard} disabled={busy || !username.trim() || !password} class="pill pill-primary w-full py-3.5 text-lg shadow-pink disabled:opacity-50">{busy ? 'Signing in…' : 'Sign in'}</button>
			</div>
		</form>
	{/if}
</Shell>
