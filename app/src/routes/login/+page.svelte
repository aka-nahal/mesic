<script lang="ts">
	// Signed out: sign in to the server this page is served from. A new sign-in then goes to the
	// one-time quick setup (/setup).
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { friendlyError, type FriendlyError } from '$lib/errors';
	import { settings } from '$lib/settings.svelte';
	import { safeNext } from '$lib/nav';
	import Shell from '$lib/components/onboarding/Shell.svelte';
	import ErrorBox from '$lib/components/onboarding/ErrorBox.svelte';
	import Icon from '$lib/components/Icon.svelte';

	const nextParam = page.url.searchParams.get('next');
	const next = nextParam ? safeNext(nextParam) : null;
	let username = $state(''), password = $state('');
	let error = $state<FriendlyError | null>(null);
	let busy = $state(false);
	const total = 3; // sign in, quick setup, done

	/** Already signed in (an old tab, Back): nothing to do here. */
	$effect(() => {
		api.session().then((s) => s && goto(next ?? '/', { replaceState: true })).catch(() => {});
	});

	async function signIn(e: SubmitEvent) {
		e.preventDefault();
		busy = true;
		error = null;
		try {
			await api.login(location.origin, username.trim(), password);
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

<Shell step={0} {total}>
	<form onsubmit={signIn} class="flex flex-1 flex-col">
		<p class="eyebrow">Welcome back</p>
		<h1 class="h-display mt-2 text-4xl sm:text-5xl">Sign in to Mesic</h1>
		<p class="mt-3 text-muted">Your music, from your own server.</p>
		<label for="ob-user" class="mt-6 mb-1.5 block text-sm font-bold">Username</label>
		<input id="ob-user" bind:value={username} required autocomplete="username" autocapitalize="off" spellcheck="false" class={field} />
		<label for="ob-pass" class="mt-4 mb-1.5 block text-sm font-bold">Password</label>
		<input id="ob-pass" bind:value={password} type="password" required autocomplete="current-password" class={field} />
		<p class="mt-3 flex items-start gap-2 rounded-2xl bg-frost px-3 py-2.5 text-xs text-muted"><Icon name="info" size={16} class="mt-px shrink-0 text-pink-text" />No account yet? Ask your server's admin for one; Mesic servers have no public sign-up.</p>
		{#if error}<div class="mt-4"><ErrorBox {error} /></div>{/if}
		<div class="mt-auto pt-8">
			<button disabled={busy || !username.trim() || !password} class="pill pill-primary w-full py-3.5 text-lg shadow-pink disabled:opacity-50">{busy ? 'Signing in…' : 'Sign in'}</button>
		</div>
	</form>
</Shell>
