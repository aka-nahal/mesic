<script lang="ts">
	import '../app.css';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { initConnect } from '$lib/connect.svelte';
	import { downloads } from '$lib/downloads.svelte';
	import MiniPlayer from '$lib/components/MiniPlayer.svelte';
	import Icon from '$lib/components/Icon.svelte';

	let { children } = $props();
	let ready = $state(false);

	$effect(() => {
		api.session().then(async (s) => {
			if (!s) await goto('/login');
			else {
				await playback.init().catch((e) => (playback.error = String(e)));
				initConnect().catch(() => {});
				downloads.init().catch(() => {});
			}
			ready = true;
		});
	});

	const tabs = [
		{ href: '/', label: 'Home', icon: 'home' },
		{ href: '/search', label: 'Search', icon: 'search' },
		{ href: '/library', label: 'Library', icon: 'library' },
		{ href: '/settings', label: 'Settings', icon: 'settings' }
	] as const;
	const chrome = $derived(page.url.pathname !== '/login' && page.url.pathname !== '/now');
</script>

<div class="mx-auto flex h-dvh max-w-3xl flex-col">
	{#if chrome && downloads.offline}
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
		<MiniPlayer />
		<nav class="flex justify-around border-t border-neutral-800 pb-[env(safe-area-inset-bottom)]" aria-label="Main">
			{#each tabs as t (t.href)}
				<a href={t.href} class="flex flex-col items-center px-4 py-2 text-xs {page.url.pathname === t.href ? 'text-white' : 'text-neutral-500'}" aria-current={page.url.pathname === t.href ? 'page' : undefined}>
					<Icon name={t.icon} size={22} />{t.label}
				</a>
			{/each}
		</nav>
	{/if}
</div>
