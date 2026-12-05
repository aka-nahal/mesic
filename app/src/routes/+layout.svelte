<script lang="ts">
	import '../app.css';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { connect, initConnect } from '$lib/connect.svelte';
	import { group, initGroup } from '$lib/group.svelte';
	import { downloads } from '$lib/downloads.svelte';
	import { initDeepLinks } from '$lib/deeplink';
	import { loadServerDefaults } from '$lib/settings.svelte';
	import MiniPlayer from '$lib/components/MiniPlayer.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Toasts from '$lib/components/Toasts.svelte';
	import DevicePicker from '$lib/components/DevicePicker.svelte';
	import StartGroup from '$lib/components/StartGroup.svelte';
	import UpdateBanner from '$lib/components/UpdateBanner.svelte';
	import { initUpdates } from '$lib/updates.svelte';
	import { isTauri } from '$lib/platform';
	import { onUnauthorized } from '$lib/web/http';

	let { children } = $props();
	let ready = $state(false);
	let signedIn = $state(false);

	/** Pages a guest (no account) may see: group invites and the session itself. */
	const guestPage = (p: string) => p.startsWith('/join') || p === '/group';

	// In a browser (the web player) there are no downloads, Connect, group play, deep links or
	// app updates: those need the Mesic app.
	$effect(() => {
		if (isTauri) return;
		onUnauthorized(() => {
			signedIn = false;
			if (page.url.pathname !== '/login') void goto('/login');
		});
	});

	$effect(() => {
		api.session().catch(() => null).then(async (s) => {
			signedIn = !!s;
			if (!s) {
				if (!isTauri) {
					if (page.url.pathname !== '/login') await goto('/login');
				} else {
					if (!guestPage(page.url.pathname)) await goto('/login');
					await playback.init().catch(() => {});
					initGroup().catch(() => {});
				}
			} else {
				await playback.init().catch((e) => (playback.error = String(e)));
				if (isTauri) {
					initConnect().catch(() => {});
					initGroup().catch(() => {});
					downloads.init().catch(() => {});
				}
				void loadServerDefaults();
			}
			ready = true;
			if (!isTauri) return;
			void initDeepLinks((p) => void goto(p));
			api.platform().then((os) => initUpdates(os)).catch(() => {});
		});
	});

	const tabs = [
		{ href: '/', label: 'Home', icon: 'home' },
		{ href: '/search', label: 'Search', icon: 'search' },
		{ href: '/library', label: 'Library', icon: 'library' },
		{ href: '/settings', label: 'Settings', icon: 'settings' }
	] as const;
	const chrome = $derived(page.url.pathname !== '/login' && page.url.pathname !== '/now' && !page.url.pathname.startsWith('/settings/calibrate'));
</script>

<div class="mx-auto flex h-dvh max-w-3xl flex-col">
	{#if chrome && isTauri && downloads.offline}
		<div role="status"><a href="/downloads" class="flex items-center justify-center gap-2 bg-neutral-800 py-1 text-xs text-neutral-300">
			<Icon name="offline" size={14} />Offline: playing downloads; likes and plays sync later{downloads.lockMessage ? ` · ${downloads.lockMessage}` : ''}
		</a></div>
	{:else if chrome && downloads.lockMessage && downloads.items.some((i) => i.state === 'done')}
		<div role="status"><a href="/downloads" class="block bg-amber-900/40 py-1 text-center text-xs text-amber-200">{downloads.lockMessage}</a></div>
	{/if}
	<main class="flex-1 overflow-y-auto px-4 pb-4">
		{#if ready}{@render children()}{/if}
	</main>
	{#if chrome}
		{#if isTauri}<UpdateBanner />{/if}
		{#if connect.resumeOffer}
			<div class="flex items-center gap-2 bg-lime-400/10 px-3 py-2 text-sm" role="status">
				<span class="min-w-0 flex-1 truncate">Resume <b>{connect.resumeOffer.track.title}</b> from {connect.resumeOffer.device}?</span>
				<button onclick={() => connect.acceptResume()} class="rounded-full bg-lime-400 px-3 py-1 font-semibold text-black">Resume</button>
				<button onclick={() => (connect.resumeOffer = null)} aria-label="Dismiss" class="p-1 text-neutral-400"><Icon name="close" size={18} /></button>
			</div>
		{/if}
		{#if group.active && !playback.current && page.url.pathname !== '/group'}
			<a href="/group" class="flex items-center gap-2 bg-neutral-900 px-3 py-2 text-sm text-lime-300"><Icon name="group" size={18} />Group session {group.code}</a>
		{/if}
		<MiniPlayer />
		{#if signedIn}
			<nav class="flex justify-around border-t border-neutral-800 pb-[env(safe-area-inset-bottom)]" aria-label="Main">
				{#each tabs as t (t.href)}
					<a href={t.href} class="flex flex-col items-center px-4 py-2 text-xs {page.url.pathname === t.href ? 'text-white' : 'text-neutral-500'}" aria-current={page.url.pathname === t.href ? 'page' : undefined}>
						<Icon name={t.icon} size={22} />{t.label}
					</a>
				{/each}
			</nav>
		{/if}
	{/if}
</div>
<Toasts />
{#if isTauri}
	<DevicePicker />
	<StartGroup />
{/if}
