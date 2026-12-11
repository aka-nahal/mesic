<script lang="ts">
	import '../app.css';
	import { tick } from 'svelte';
	import { afterNavigate, beforeNavigate, goto } from '$app/navigation';
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { loadServerDefaults, persistSettings, settings } from '$lib/settings.svelte';
	import { setOriginalAllowed } from '$lib/quality.svelte';
	import { theme } from '$lib/theme.svelte';
	import { exitFullscreen, fullscreen, initFullscreen, toggleFullscreen } from '$lib/fullscreen.svelte';
	import { friendreqs } from '$lib/friendreqs.svelte';
	import { library } from '$lib/library.svelte';
	import { session } from '$lib/session.svelte';
	import MiniPlayer from '$lib/components/MiniPlayer.svelte';
	import PlayerBar from '$lib/components/PlayerBar.svelte';
	import PlayerSheet from '$lib/components/PlayerSheet.svelte';
	import Sidebar from '$lib/components/shell/Sidebar.svelte';
	import BottomNav from '$lib/components/shell/BottomNav.svelte';
	import Toasts from '$lib/components/Toasts.svelte';
	import ConfirmDialog from '$lib/components/ConfirmDialog.svelte';
	import AddToPlaylist from '$lib/components/AddToPlaylist.svelte';
	import QualitySheet from '$lib/components/quality/QualitySheet.svelte';
	import { confirmState } from '$lib/confirm.svelte';
	import { SEEK_STEP_MS, VOLUME_STEP, shortcutFor } from '$lib/shortcuts';
	import { errorText } from '$lib/toast.svelte';
	import { onUnauthorized } from '$lib/web/http';
	import { DESKTOP_MIN, PHONE_LANDSCAPE_QUERY, WIDE_MIN, ui } from '$lib/ui.svelte';
	import { hasBack, tabOf } from '$lib/phonenav';
	import Icon from '$lib/components/Icon.svelte';

	let { children } = $props();
	let ready = $state(false);
	let signedIn = $state(false);

	theme.init();
	initFullscreen();

	// The session cookie expired or was revoked: back to sign in.
	$effect(() => {
		onUnauthorized(() => {
			signedIn = false;
			session.user = null;
			friendreqs.stop();
			if (page.url.pathname !== '/login') void goto('/login');
		});
	});

	$effect(() => {
		api.session().catch(() => null).then(async (s) => {
			signedIn = !!s;
			if (!s) {
				if (page.url.pathname !== '/login') await goto('/login');
			} else {
				session.user = s.user;
				session.server = s.server;
				session.allowOriginal = s.allowOriginal;
				setOriginalAllowed(s.allowOriginal);
				// Already signed in (an upgrade, or a reload): the first-run quick setup is for new sign-ins only.
				if (!settings.onboarded && page.url.pathname !== '/setup') {
					settings.onboarded = true;
					persistSettings();
				}
				await playback.init().catch((e) => (playback.error = errorText(e)));
				void loadServerDefaults();
				friendreqs.start();
				void library.load();
			}
			ready = true;
		});
	});

	const onboarding = (p: string) => p === '/login' || p === '/setup';
	/** Sidebar, nav and player (not on sign in and quick setup; /now only redirects). */
	const chrome = $derived(!onboarding(page.url.pathname) && page.url.pathname !== '/now');

	// ---------- shell width: desktop shell from 900 px, roomier from 1280 px ----------
	const wideQuery = matchMedia(`(min-width: ${DESKTOP_MIN}px)`);
	const widerQuery = matchMedia(`(min-width: ${WIDE_MIN}px)`);
	const landQuery = matchMedia(PHONE_LANDSCAPE_QUERY);
	ui.wide = wideQuery.matches;
	ui.wider = widerQuery.matches;
	ui.phoneLandscape = landQuery.matches;
	$effect(() => {
		const a = (e: MediaQueryListEvent) => (ui.wide = e.matches);
		const b = (e: MediaQueryListEvent) => (ui.wider = e.matches);
		const c = (e: MediaQueryListEvent) => (ui.phoneLandscape = e.matches);
		wideQuery.addEventListener('change', a);
		widerQuery.addEventListener('change', b);
		landQuery.addEventListener('change', c);
		return () => {
			wideQuery.removeEventListener('change', a);
			widerQuery.removeEventListener('change', b);
			landQuery.removeEventListener('change', c);
		};
	});
	const desktop = $derived(chrome && signedIn && ui.wide);

	const sheetOpen = $derived(!!page.state.sheet);
	/** Something modal covers the shell: a sheet dialog, the confirm dialog or the stage. */
	const covered = $derived(ui.modals > 0 || confirmState.open || fullscreen.on);
	$effect(() => {
		document.documentElement.toggleAttribute('data-desktop', desktop);
	});

	// ---------- keyboard shortcuts ----------
	async function onShortcut(e: KeyboardEvent) {
		const p = page.url.pathname;
		if (!ready || onboarding(p) || confirmState.open || ui.modals > 0) return;
		const s = shortcutFor(e);
		if (!s) return;
		const t = playback.current;
		if (s === 'escape') {
			// Now Playing closes itself on Escape (PlayerSheet); the layout only leaves the stage.
			if (fullscreen.on) {
				e.preventDefault();
				exitFullscreen();
			}
			return;
		}
		if (s === 'search' || s === 'settings') {
			if (!signedIn) return;
			e.preventDefault();
			if (fullscreen.on) exitFullscreen();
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
		if (s === 'volume-up' || s === 'volume-down') {
			e.preventDefault();
			playback.setVolume(playback.volume + (s === 'volume-up' ? VOLUME_STEP : -VOLUME_STEP));
			return;
		}
		if (!t) return;
		e.preventDefault();
		if (s === 'fullscreen') toggleFullscreen();
		else if (s === 'toggle') void playback.toggle();
		else if (s === 'next') playback.next();
		else if (s === 'prev') playback.prev();
		else {
			const to = playback.positionMs + (s === 'forward' ? SEEK_STEP_MS : -SEEK_STEP_MS);
			void playback.seek(Math.max(0, t.duration_ms ? Math.min(t.duration_ms - 500, to) : to));
		}
	}

	// ---------- desktop content panel: scroll position per route ----------
	let panel = $state<HTMLElement>();
	const scrolls = new Map<string, number>();
	beforeNavigate((nav) => {
		if (panel && nav.from) scrolls.set(nav.from.url.pathname, panel.scrollTop);
	});
	afterNavigate((nav) => {
		const el = panel;
		if (!el || nav.from?.url.pathname === nav.to?.url.pathname) return;
		const want = scrolls.get(nav.to?.url.pathname ?? '') ?? 0;
		el.scrollTop = want;
		if (!want) return;
		// Pages load their data after mounting: keep trying while the content grows.
		let tries = 0;
		const again = () => {
			if (!panel || panel.scrollTop >= want - 1 || ++tries > 20) return;
			panel.scrollTop = want;
			setTimeout(again, 50);
		};
		setTimeout(again, 50);
	});

	// ---------- phones: the tab a pushed page came from, and Back ----------
	let lastTab = $state('/');
	let navigated = false;
	afterNavigate((nav) => {
		const tab = tabOf(page.url.pathname);
		if (tab) lastTab = tab;
		if (nav.from) navigated = true;
	});
	const back = $derived(chrome && signedIn && !ui.wide && hasBack(page.url.pathname, page.url.searchParams));
	/** Back within the app, else (opened from a link) to the tab the page belongs under. */
	function goBack() {
		if (navigated) history.back();
		else void goto(tabOf(page.url.pathname) ?? lastTab);
	}

	// ---------- the full-screen stage: its code (visualizer and all) loads when first needed ----------
	type StageComponent = typeof import('$lib/components/fullscreen/Stage.svelte').default;
	let Stage = $state<StageComponent | null>(null);
	let stageLoading: Promise<unknown> | null = null;
	const loadStage = () => (stageLoading ??= import('$lib/components/fullscreen/Stage.svelte').then((m) => (Stage = m.default)));
	$effect(() => {
		if (fullscreen.on) void loadStage();
		// Something to play: fetch it ahead in an idle moment, so the first open isn't waiting.
		else if (playback.current && !stageLoading) {
			const idle = window.requestIdleCallback ?? ((f: () => void) => setTimeout(f, 2000));
			idle(() => void loadStage());
		}
	});

	/** Height of the phone dock (mini player + bottom nav). */
	let dockH = $state(0);
	$effect(() => {
		const h = !chrome ? 0 : desktop ? 88 : dockH;
		document.documentElement.style.setProperty('--dock-h', `${h}px`);
	});
</script>

<svelte:window onkeydown={onShortcut} />

{#if desktop}
	<div class="flex h-dvh flex-col overflow-hidden bg-bg" inert={covered}>
		<div class="flex min-h-0 flex-1" inert={sheetOpen}>
			<Sidebar />
			<main bind:this={panel} class="panel relative mt-2 mr-2 min-w-0 flex-1 overflow-y-auto overscroll-contain rounded-md bg-surface" style="scrollbar-gutter: stable; {ui.panelWash ?? ''}">
				<div class="gutter mx-auto w-full max-w-[1600px] pb-10">
					{#if ready}{@render children()}{/if}
				</div>
			</main>
		</div>
		<PlayerBar />
	</div>
{:else}
	<div class="flex min-h-dvh flex-col" inert={covered || (chrome && sheetOpen)}>
		<main class="gutter mx-auto w-full max-w-3xl flex-1" style="padding-bottom: {chrome ? `${dockH + 8}px` : '0px'}">
			{#if ready && back}
				<div class="-ml-2 flex h-12 items-center"><button type="button" class="icon-btn text-fg" aria-label="Back" onclick={goBack}><Icon name="back" size={24} /></button></div>
			{/if}
			{#if ready}{@render children()}{/if}
		</main>
		{#if chrome}
			<div bind:clientHeight={dockH} class="dock fixed inset-x-0 bottom-0 z-20 {signedIn ? '' : 'pb-[env(safe-area-inset-bottom)]'}">
				<div class="mini pb-2"><MiniPlayer /></div>
				{#if signedIn}<BottomNav {lastTab} />{/if}
			</div>
		{/if}
	</div>
{/if}
{#if chrome}<PlayerSheet />{/if}
<Toasts />
<ConfirmDialog />
<AddToPlaylist />
<QualitySheet />
{#if fullscreen.on && Stage}<Stage />{/if}

<style>
	/* A header's wash (usePanelWash): painted by the panel so it also covers the scrollbar gutter,
	   and scrolls with the content. */
	.panel {
		background-repeat: no-repeat;
		background-attachment: local;
	}
	/* Phones in landscape: the mini player and the tabs stay clear of the notch. */
	.dock {
		padding-left: env(safe-area-inset-left);
		padding-right: env(safe-area-inset-right);
	}
	.mini {
		opacity: calc(1 - 1.6 * var(--sheet-v, 0));
		transform: translateY(calc(var(--sheet-v, 0) * 40px));
	}
</style>
