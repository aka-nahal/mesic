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
	let username = $state(''),
		password = $state('');
	let error = $state<FriendlyError | null>(null);
	let busy = $state(false);
	let reveal = $state(false);
	const host = typeof location === 'undefined' ? '' : location.host;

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
</script>

<svelte:head><title>Mesic · Sign in</title></svelte:head>

<Shell step={0} total={2}>
	<form onsubmit={signIn} class="flex flex-col">
		<h2 class="text-[20px] leading-tight font-extrabold tracking-[-0.3px]">Sign in</h2>
		<p class="mt-1.5 text-body-sm text-fg-2">With your account on <span class="font-semibold text-fg">{host}</span></p>

		<label for="ob-user" class="mt-6 mb-2 block text-label text-fg-2">Username</label>
		<input id="ob-user" bind:value={username} required autocomplete="username" autocapitalize="off" spellcheck="false" class="field {error ? 'field-error' : ''}" />

		<label for="ob-pass" class="mt-4 mb-2 block text-label text-fg-2">Password</label>
		<div class="relative">
			<input id="ob-pass" bind:value={password} type={reveal ? 'text' : 'password'} required autocomplete="current-password" class="field pr-14 {error ? 'field-error' : ''}" />
			<button
				type="button"
				onclick={() => (reveal = !reveal)}
				aria-label={reveal ? 'Hide password' : 'Show password'}
				aria-pressed={reveal}
				class="absolute top-1/2 right-2 grid h-10 w-10 -translate-y-1/2 place-items-center rounded-full text-fg-3 transition-colors hover:text-fg"
			>
				<Icon name={reveal ? 'eye-off' : 'eye'} size={22} />
			</button>
		</div>

		{#if error}<div class="mt-4"><ErrorBox {error} /></div>{/if}

		<button type="submit" disabled={busy || !username.trim() || !password} class="btn btn-primary mt-6 h-12 w-full text-[16px]">
			{#if busy}<span class="spinner" aria-hidden="true"></span>Signing in…{:else}Sign in{/if}
		</button>

		<p class="mt-5 flex items-start gap-2 text-caption text-fg-3"><Icon name="info" size={16} class="mt-px shrink-0" />No account yet? Ask your server's admin for one; Mesic servers have no public sign-up.</p>
	</form>
</Shell>

<style>
	.spinner {
		width: 18px;
		height: 18px;
		border-radius: 999px;
		border: 2px solid rgb(255 255 255 / 0.35);
		border-top-color: #fff;
		animation: m-spin 0.8s linear infinite;
	}
	@media (prefers-reduced-motion: reduce) {
		.spinner {
			animation-duration: 2.4s;
		}
	}
</style>
