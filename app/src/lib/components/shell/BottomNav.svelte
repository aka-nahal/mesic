<script lang="ts">
	// Phone bottom navigation (the app's _PhoneShell NavigationBar): Home, Search, Library. Library
	// carries the friend request count (Friends lives under Library on phones). Fades and slides
	// down while the Now Playing sheet opens (--sheet-v, set by PlayerSheet).
	import { page } from '$app/state';
	import { badgeCount, friendreqs } from '$lib/friendreqs.svelte';
	import { activeTab } from '$lib/phonenav';
	import Icon, { type IconName } from '../Icon.svelte';

	/** The tab the current page was opened from (pages like albums light it up). */
	let { lastTab = '/' }: { lastTab?: string } = $props();

	const tabs: { href: string; label: string; icon: IconName; on: IconName; badge?: boolean }[] = [
		{ href: '/', label: 'Home', icon: 'home', on: 'home-fill' },
		{ href: '/search', label: 'Search', icon: 'search', on: 'search-fill' },
		{ href: '/library', label: 'Library', icon: 'library', on: 'library-fill', badge: true }
	];
	const path = $derived(page.url.pathname);
	const current = $derived(activeTab(path, lastTab));
	const active = (href: string) => href === current;
	const waiting = $derived(friendreqs.incoming.length);
</script>

<nav class="bnav flex h-[calc(62px+env(safe-area-inset-bottom))] items-start justify-around pb-[env(safe-area-inset-bottom)]" aria-label="Main">
	{#each tabs as t (t.href)}
		{@const on = active(t.href)}
		<a href={t.href} class="flex h-[62px] min-w-20 flex-col items-center justify-center gap-1 text-[12px] {on ? 'font-bold text-fg' : 'font-medium text-fg-3'}" aria-current={on ? 'page' : undefined}>
			<span class="relative grid h-8 place-items-center rounded-full transition-colors {on ? 'bg-accent/18 px-[18px] text-accent-strong' : 'px-[18px]'}">
				<Icon name={on ? t.on : t.icon} size={24} />
				{#if t.badge && waiting > 0}
					<span class="absolute -top-1 right-1 grid h-4 min-w-4 place-items-center rounded-full bg-accent px-1 text-[10px] font-bold text-on-accent" aria-label="{waiting} waiting">{badgeCount(waiting)}</span>
				{/if}
			</span>
			{t.label}
		</a>
	{/each}
</nav>

<style>
	.bnav {
		backdrop-filter: blur(24px);
		-webkit-backdrop-filter: blur(24px);
		background: linear-gradient(color-mix(in srgb, var(--m-bg) 88%, transparent), color-mix(in srgb, var(--m-bg) 98%, transparent));
		opacity: calc(1 - 1.6 * var(--sheet-v, 0));
		transform: translateY(calc(var(--sheet-v, 0) * 40px));
	}
</style>
