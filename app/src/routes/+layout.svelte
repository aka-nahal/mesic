<script lang="ts">
	import '../app.css';
	import { tick } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { loadServerDefaults, persistSettings, settings } from '$lib/settings.svelte';
	import MiniPlayer from '$lib/components/MiniPlayer.svelte';
	import PlayerBar from '$lib/components/PlayerBar.svelte';
	import PlayerSheet from '$lib/components/PlayerSheet.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Toasts from '$lib/components/Toasts.svelte';
	import ConfirmDialog from '$lib/components/ConfirmDialog.svelte';
	import { confirmState } from '$lib/confirm.svelte';
	import { SEEK_STEP_MS, shortcutFor } from '$lib/shortcuts';
	import { onUnauthorized } from '$lib/web/http';
	import { ui } from '$lib/ui.svelte';

	let { children } = $props();
	let ready = $state(false);
	let signedIn = $state(false);

	// The session cookie expired or was revoked: back to sign in.
	$effect(() => {
		onUnauthorized(() => {
			signedIn = false;
			if (page.url.pathname !== '/login') void goto('/login');
		});
	});

	$effect(() => {
		api.session().catch(() => null).then(async (s) => {
			signedIn = !!s;
			if (!s) {
				if (page.url.pathname !== '/login') await goto('/login');
			} else {
				// Already signed in (an upgrade, or a reload): the first-run quick setup is for new sign-ins only.
				if (!settings.onboarded && page.url.pathname !== '/setup') {
					settings.onboarded = true;
					persistSettings();
				}
				await playback.init().catch((e) => (playback.error = String(e)));
				void loadServerDefaults();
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
	/** The sidebar adds Friends; the narrow tab bar keeps four tabs (Friends is on Home and in Library). */
	const sideTabs = [...tabs.slice(0, 3), { href: '/friends', label: 'Friends', icon: 'friends' }, tabs[3]] as const;
	const more = [
		{ href: '/queue', label: 'Queue', icon: 'queue' },
		{ href: '/history', label: 'History', icon: 'history' },
		{ href: '/wrapped', label: 'Wrapped', icon: 'chart' }
	] as const;
	const onboarding = (p: string) => p === '/login' || p === '/setup';
	const chrome = $derived(!onboarding(page.url.pathname) && page.url.pathname !== '/now');

	// Wide (1024px+): sidebar and bottom player bar; narrower: tab bar and floating mini player.
	const wideQuery = matchMedia('(min-width: 1024px)');
	ui.wide = wideQuery.matches;
	$effect(() => {
		const on = (e: MediaQueryListEvent) => (ui.wide = e.matches);
		wideQuery.addEventListener('change', on);
		return () => wideQuery.removeEventListener('change', on);
	});

	const sheetOpen = $derived(!!page.state.sheet);
	// ---------- desktop keyboard shortcuts ----------
	async function onShortcut(e: KeyboardEvent) {
		const p = page.url.pathname;
		if (!ready || onboarding(p) || confirmState.open) return;
		// Any other modal dialog owns the keyboard; the player sheet doesn't.
		if (document.querySelector('[aria-modal="true"]:not([data-player-sheet])')) return;
		const s = shortcutFor(e);
		if (!s) return;
		const t = playback.current;
		if (s === 'search' || s === 'settings') {
			if (!signedIn) return;
			e.preventDefault();
			const to = s === 'search' ? '/search' : '/settings';
			// From the player sheet, replace its history entry (like a link inside it does).
			if (p !== to || page.state.sheet) await goto(to, { replaceState: !!page.state.sheet });
			if (s === 'search') {
				await tick();
				const input = document.getElementById('search-input') as HTMLInputElement | null;
				input?.focus();
				input?.select();
			}
			return;
		}
		if (!t) return;
		e.preventDefault();
		if (s === 'toggle') void playback.toggle();
		else if (s === 'next') playback.next();
		else if (s === 'prev') playback.prev();
		else {
			const to = playback.positionMs + (s === 'forward' ? SEEK_STEP_MS : -SEEK_STEP_MS);
			void playback.seek(Math.max(0, t.duration_ms ? Math.min(t.duration_ms - 500, to) : to));
		}
	}

	/** Height of the bottom dock (banners, mini player or player bar, tab bar). */
	let dockH = $state(0);
	$effect(() => {
		document.documentElement.style.setProperty('--dock-h', `${chrome ? dockH : 0}px`);
	});
</script>

<svelte:window onkeydown={onShortcut} />

<div class="flex h-[calc(100dvh-env(safe-area-inset-top))] flex-col" inert={sheetOpen || confirmState.open}>
	<div class="flex min-h-0 flex-1">
		{#if chrome && signedIn && ui.wide}
			<aside class="flex w-60 shrink-0 flex-col overflow-y-auto border-r border-line bg-white/55 px-3 py-6 xl:w-64">
				<a href="/" class="mb-7 flex items-center gap-2.5 rounded-xl px-3 text-2xl font-black tracking-[-0.04em] text-primary">
					<svg class="h-8 w-8" viewBox="0 0 64 64" aria-hidden="true"><rect width="64" height="64" rx="16" fill="currentColor" /><rect x="15" y="22" width="8" height="24" rx="4" fill="#fff" /><rect x="28" y="12" width="8" height="40" rx="4" fill="#fff" /><rect x="41" y="25" width="8" height="15" rx="4" class="fill-peach" /></svg>
					Mesic
				</a>
				<nav aria-label="Main" class="flex flex-col gap-1">
					{#each sideTabs as t (t.href)}
						{@const on = page.url.pathname === t.href}
						<a href={t.href} class="flex items-center gap-3 rounded-full px-4 py-2.5 font-bold transition-colors {on ? 'bg-primary text-white shadow-pink' : 'text-ink hover:bg-mist hover:text-sea'}" aria-current={on ? 'page' : undefined}>
							<Icon name={t.icon} size={22} />{t.label}
						</a>
					{/each}
				</nav>
				<p class="mt-7 mb-2 px-4 text-xs font-bold tracking-[0.16em] text-pink-text uppercase">Your music</p>
				<nav aria-label="More" class="flex flex-col gap-1">
					{#each more as m (m.href)}
						{@const on = page.url.pathname.startsWith(m.href)}
						<a href={m.href} class="flex items-center gap-3 rounded-full px-4 py-2 text-sm font-semibold transition-colors {on ? 'bg-tint text-sea' : 'text-muted hover:bg-mist hover:text-sea'}" aria-current={on ? 'page' : undefined}>
							<Icon name={m.icon} size={20} />{m.label}
						</a>
					{/each}
				</nav>
			</aside>
		{/if}

		<div class="relative flex min-w-0 flex-1 flex-col">
			<main class="flex-1 overflow-y-auto px-4 sm:px-6 lg:px-10" style="padding-bottom: {chrome && !ui.wide ? `calc(${dockH}px + 1.5rem)` : '2rem'}">
				<div class="mx-auto w-full max-w-3xl lg:max-w-6xl">
					{#if ready}{@render children()}{/if}
				</div>
			</main>
			{#if chrome && !ui.wide}
				<!-- narrow: floating dock over the content -->
				<div bind:clientHeight={dockH} class="pointer-events-none absolute inset-x-0 bottom-0 z-20 bg-gradient-to-t from-frost via-frost/85 to-transparent pt-6 {signedIn ? '' : 'pb-[env(safe-area-inset-bottom)]'}">
					<div class="pointer-events-auto"><MiniPlayer /></div>
					{#if signedIn}
						<nav class="pointer-events-auto flex justify-around border-t border-line bg-white/90 pb-[env(safe-area-inset-bottom)] backdrop-blur-md" aria-label="Main">
							{#each tabs as t (t.href)}
								{@const on = page.url.pathname === t.href}
								<a href={t.href} class="flex flex-col items-center gap-0.5 px-4 py-2 text-xs font-bold transition-colors {on ? 'text-pink-text' : 'text-muted hover:text-sea'}" aria-current={on ? 'page' : undefined}>
									<span class="grid h-7 w-12 place-items-center rounded-full transition-colors {on ? 'bg-tint' : ''}"><Icon name={t.icon} size={22} /></span>{t.label}
								</a>
							{/each}
						</nav>
					{/if}
				</div>
			{/if}
		</div>
	</div>
	{#if chrome && ui.wide}
		<div bind:clientHeight={dockH}>
			<PlayerBar />
		</div>
	{/if}
</div>
<PlayerSheet />
<Toasts />
<ConfirmDialog />
