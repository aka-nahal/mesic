<script lang="ts">
	// Desktop sidebar (the app's _DesktopShell sidebar): logo, Home / Search / Library, YOUR MUSIC,
	// TOGETHER, the user's playlists (they scroll with the destinations), Settings and the account
	// row pinned at the bottom.
	import { page } from '$app/state';
	import { badgeCount, friendreqs } from '$lib/friendreqs.svelte';
	import { library } from '$lib/library.svelte';
	import { hostOf, session } from '$lib/session.svelte';
	import { ui } from '$lib/ui.svelte';
	import Icon, { type IconName } from '../Icon.svelte';
	import Logo from '../Logo.svelte';
	import PlaylistCover from '../PlaylistCover.svelte';

	type Dest = { href: string; label: string; icon: IconName; on: IconName; active: (p: string, q: URLSearchParams) => boolean; badge?: () => number };
	const pre = (h: string) => (p: string) => p === h || p.startsWith(`${h}/`);
	const main: Dest[] = [
		{ href: '/', label: 'Home', icon: 'home', on: 'home-fill', active: (p) => p === '/' },
		{ href: '/search', label: 'Search', icon: 'search', on: 'search-fill', active: pre('/search') },
		{ href: '/library', label: 'Library', icon: 'library', on: 'library-fill', active: (p, q) => p === '/library' && q.get('tab') !== 'liked' }
	];
	const yours: Dest[] = [
		{ href: '/library?tab=liked', label: 'Liked Songs', icon: 'heart', on: 'heart-fill', active: (p, q) => p === '/library' && q.get('tab') === 'liked' },
		{ href: '/history', label: 'History', icon: 'history', on: 'history', active: pre('/history') }
	];
	const together: Dest[] = [
		{ href: '/friends', label: 'Friends', icon: 'friends', on: 'friends-fill', active: pre('/friends'), badge: () => friendreqs.incoming.length },
		{ href: '/wrapped', label: 'Wrapped', icon: 'wrapped', on: 'wrapped', active: pre('/wrapped') }
	];
	const settingsDest: Dest = { href: '/settings', label: 'Settings', icon: 'settings', on: 'settings-fill', active: pre('/settings') };
	const path = $derived(page.url.pathname);
	const query = $derived(page.url.searchParams);
</script>

{#snippet item(d: Dest)}
	{@const on = d.active(path, query)}
	{@const n = d.badge?.() ?? 0}
	<a href={d.href} class="nav relative flex h-10 items-center gap-3 rounded-sm px-3 text-[14px] transition-colors {on ? 'on font-bold text-fg' : 'font-semibold text-fg-2 hover:bg-surface hover:text-fg'}" aria-current={on ? 'page' : undefined}>
		<Icon name={on ? d.on : d.icon} size={22} class={on ? 'text-accent-strong' : ''} />
		<span class="min-w-0 flex-1 truncate">{d.label}</span>
		{#if n > 0}<span class="grid h-5 min-w-5 place-items-center rounded-full bg-accent px-1.5 text-[11px] font-bold text-on-accent" aria-label="{n} waiting">{badgeCount(n)}</span>{/if}
	</a>
{/snippet}

<aside class="flex h-full shrink-0 flex-col bg-bg {ui.wider ? 'w-[260px]' : 'w-[232px]'}" aria-label="Sidebar">
	<a href="/" class="mx-2 mt-5 mb-4 inline-flex self-start rounded-sm px-3 py-1" aria-label="Mesic home"><Logo size={26} wordmark /></a>
	<nav class="flex min-h-0 flex-1 flex-col overflow-y-auto px-2 pb-2" aria-label="Main">
		<div class="flex flex-col gap-0.5">{#each main as d (d.href)}{@render item(d)}{/each}</div>
		<p class="eyebrow mt-5 mb-1 px-3 text-fg-3">Your music</p>
		<div class="flex flex-col gap-0.5">{#each yours as d (d.href)}{@render item(d)}{/each}</div>
		<p class="eyebrow mt-5 mb-1 px-3 text-fg-3">Together</p>
		<div class="flex flex-col gap-0.5">{#each together as d (d.href)}{@render item(d)}{/each}</div>
		<p class="eyebrow mt-5 mb-1 px-3 text-fg-3">Playlists</p>
		<div class="flex flex-col gap-0.5">
			{#each library.playlists as p (p.id)}
				{@const on = path === `/playlist/${p.id}`}
				<a href="/playlist/{p.id}" class="nav relative flex h-[38px] items-center gap-3 rounded-sm px-3 text-[14px] transition-colors {on ? 'on font-bold text-fg' : 'font-semibold text-fg-2 hover:bg-surface hover:text-fg'}" aria-current={on ? 'page' : undefined}>
					<PlaylistCover playlist={p} class="h-[26px] w-[26px] shrink-0 rounded-[5px]" />
					<span class="min-w-0 flex-1 truncate">{p.name}</span>
				</a>
			{:else}
				{#if library.loaded}<p class="px-3 py-1 text-caption text-fg-3">Playlists you make show up here.</p>
				{:else if library.failed}<button type="button" class="px-3 py-1 text-left text-caption text-fg-2 hover:text-fg" onclick={() => library.load()}>Playlists didn't load. Try again</button>{/if}
			{/each}
		</div>
	</nav>
	<div class="flex flex-col gap-0.5 px-2 pt-2 pb-3">
		{@render item(settingsDest)}
		{#if session.user}
			<a href="/settings?s=account" class="mt-1 flex items-center gap-3 rounded-sm px-2 py-2 hover:bg-surface">
				<span class="grid h-8 w-8 shrink-0 place-items-center rounded-full bg-accent-soft text-[14px] font-bold text-accent-strong uppercase" aria-hidden="true">{session.user.username.slice(0, 1)}</span>
				<span class="min-w-0">
					<span class="block truncate text-[13px] font-semibold">{session.user.username}</span>
					<span class="block truncate text-caption text-fg-3">{hostOf(session.server)}</span>
				</span>
			</a>
		{/if}
	</div>
</aside>

<style>
	.nav.on {
		background: linear-gradient(90deg, rgb(212 42 108 / 0.22), rgb(212 42 108 / 0.04));
	}
	.nav.on::before {
		content: '';
		position: absolute;
		left: 0;
		top: 50%;
		width: 3px;
		height: 18px;
		margin-top: -9px;
		border-radius: 0 3px 3px 0;
		background: var(--m-accent);
	}
</style>
