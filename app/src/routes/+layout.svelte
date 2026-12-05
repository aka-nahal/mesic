<script lang="ts">
	import '../app.css';
	import { tick } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { connect, initConnect } from '$lib/connect.svelte';
	import { group, initGroup } from '$lib/group.svelte';
	import { downloads } from '$lib/downloads.svelte';
	import { initDeepLinks } from '$lib/deeplink';
	import { loadServerDefaults, persistSettings, settings } from '$lib/settings.svelte';
	import MiniPlayer from '$lib/components/MiniPlayer.svelte';
	import PlayerBar from '$lib/components/PlayerBar.svelte';
	import PlayerSheet from '$lib/components/PlayerSheet.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Toasts from '$lib/components/Toasts.svelte';
	import DevicePicker from '$lib/components/DevicePicker.svelte';
	import StartGroup from '$lib/components/StartGroup.svelte';
	import UpdateBanner from '$lib/components/UpdateBanner.svelte';
	import ConfirmDialog from '$lib/components/ConfirmDialog.svelte';
	import { confirmState } from '$lib/confirm.svelte';
	import { SEEK_STEP_MS, shortcutFor } from '$lib/shortcuts';
	import { initUpdates, updates } from '$lib/updates.svelte';
	import { isDesktopApp, isTauri } from '$lib/platform';
	import { onUnauthorized } from '$lib/web/http';
	import { ui } from '$lib/ui.svelte';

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
				// Already signed in (an upgrade, or a reload): the first-run quick setup is for new sign-ins only.
				if (!settings.onboarded && page.url.pathname !== '/setup') {
					settings.onboarded = true;
					persistSettings();
				}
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
	/** The sidebar adds Friends; the narrow tab bar keeps four tabs (Friends is on Home and in Library). */
	const sideTabs = [...tabs.slice(0, 3), { href: '/friends', label: 'Friends', icon: 'friends' }, tabs[3]] as const;
	const more = [
		{ href: '/queue', label: 'Queue', icon: 'queue', app: false },
		{ href: '/history', label: 'History', icon: 'history', app: false },
		{ href: '/wrapped', label: 'Wrapped', icon: 'chart', app: false },
		{ href: '/downloads', label: 'Downloads', icon: 'download', app: true },
		{ href: '/group', label: 'Group session', icon: 'group', app: true }
	] as const;
	const onboarding = (p: string) => p === '/login' || p === '/setup';
	const chrome = $derived(!onboarding(page.url.pathname) && page.url.pathname !== '/now' && !page.url.pathname.startsWith('/settings/calibrate'));

	// Wide (1024px+, or 900px+ in the desktop app): sidebar and bottom player bar; narrower: tab
	// bar and floating mini player.
	const wideQuery = matchMedia(`(min-width: ${isDesktopApp ? 900 : 1024}px)`);
	ui.wide = wideQuery.matches;
	$effect(() => {
		const on = (e: MediaQueryListEvent) => (ui.wide = e.matches);
		wideQuery.addEventListener('change', on);
		return () => wideQuery.removeEventListener('change', on);
	});

	const sheetOpen = $derived(!!page.state.sheet);
	const hasBanners = $derived(
		(isTauri && !!updates.available && !updates.dismissed) ||
			!!connect.resumeOffer ||
			(group.active && !playback.current && page.url.pathname !== '/group')
	);
	// ---------- desktop keyboard shortcuts ----------
	async function onShortcut(e: KeyboardEvent) {
		const p = page.url.pathname;
		if (!ready || onboarding(p) || p.startsWith('/settings/calibrate') || confirmState.open || ui.startGroup || ui.devicePicker) return;
		// Any other modal dialog (update prompt, pickers…) owns the keyboard; the player sheet doesn't.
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
			const to = playback.pos + (s === 'forward' ? SEEK_STEP_MS : -SEEK_STEP_MS);
			void playback.seek(Math.max(0, t.duration_ms ? Math.min(t.duration_ms - 500, to) : to));
		}
	}

	/** Height of the bottom dock (banners, mini player or player bar, tab bar). */
	let dockH = $state(0);
	$effect(() => {
		document.documentElement.style.setProperty('--dock-h', `${chrome ? dockH : 0}px`);
	});
</script>

{#snippet banners()}
	{#if isTauri}<UpdateBanner />{/if}
	{#if connect.resumeOffer}
		<div class="flex items-center gap-2 rounded-2xl border border-line bg-white/95 px-3 py-2 text-sm shadow-pink backdrop-blur" role="status">
			<span class="min-w-0 flex-1 truncate">Resume <b>{connect.resumeOffer.track.title}</b> from {connect.resumeOffer.device}?</span>
			<button onclick={() => connect.acceptResume()} class="rounded-full bg-primary px-3 py-1 font-bold text-white transition-colors hover:bg-sea">Resume</button>
			<button onclick={() => (connect.resumeOffer = null)} aria-label="Dismiss" class="rounded-full p-1 text-muted hover:bg-mist"><Icon name="close" size={18} /></button>
		</div>
	{/if}
	{#if group.active && !playback.current && page.url.pathname !== '/group'}
		<a href="/group" class="flex items-center gap-2 rounded-2xl border border-line bg-white/95 px-3 py-2 text-sm font-semibold text-pink-text shadow-pink backdrop-blur"><Icon name="group" size={18} />Group session {group.code}</a>
	{/if}
{/snippet}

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
						{#if !m.app || isTauri}
							{@const on = page.url.pathname.startsWith(m.href)}
							<a href={m.href} class="flex items-center gap-3 rounded-full px-4 py-2 text-sm font-semibold transition-colors {on ? 'bg-tint text-sea' : 'text-muted hover:bg-mist hover:text-sea'}" aria-current={on ? 'page' : undefined}>
								<Icon name={m.icon} size={20} />{m.label}
							</a>
						{/if}
					{/each}
				</nav>
			</aside>
		{/if}

		<div class="relative flex min-w-0 flex-1 flex-col">
			{#if chrome && isTauri && downloads.offline}
				<div role="status"><a href="/downloads" class="flex items-center justify-center gap-2 bg-mist py-1 text-xs font-semibold text-pink-text">
					<Icon name="offline" size={14} />Offline: playing downloads; likes and plays sync later{downloads.lockMessage ? ` · ${downloads.lockMessage}` : ''}
				</a></div>
			{:else if chrome && downloads.lockMessage && downloads.items.some((i) => i.state === 'done')}
				<div role="status"><a href="/downloads" class="block bg-warn-soft py-1 text-center text-xs font-semibold text-warn">{downloads.lockMessage}</a></div>
			{/if}
			<main class="flex-1 overflow-y-auto px-4 sm:px-6 lg:px-10" style="padding-bottom: {chrome && !ui.wide ? `calc(${dockH}px + 1.5rem)` : '2rem'}">
				<div class="mx-auto w-full max-w-3xl lg:max-w-6xl">
					{#if ready}{@render children()}{/if}
				</div>
			</main>
			{#if chrome && !ui.wide}
				<!-- narrow: floating dock over the content -->
				<div bind:clientHeight={dockH} class="pointer-events-none absolute inset-x-0 bottom-0 z-20 bg-gradient-to-t from-frost via-frost/85 to-transparent pt-6 {signedIn ? '' : 'pb-[env(safe-area-inset-bottom)]'}">
					{#if hasBanners}<div class="pointer-events-auto mx-auto flex w-full max-w-3xl flex-col gap-2 px-3 pb-2">{@render banners()}</div>{/if}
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
			{#if hasBanners}<div class="flex flex-col gap-2 px-4 pb-2">{@render banners()}</div>{/if}
			<PlayerBar />
		</div>
	{/if}
</div>
<PlayerSheet />
<Toasts />
<ConfirmDialog />
{#if isTauri}
	<DevicePicker />
	<StartGroup />
{/if}
