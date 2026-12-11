<script lang="ts">
	// Settings, by category. Wide: a category rail (account card on top) and the chosen panel.
	// Narrow: the categories as grouped cards; each opens as its own screen (Back returns).
	// The category lives in the URL (/settings?s=appearance) so links and Back work.
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { persistSettings } from '$lib/settings.svelte';
	import { hostOf, session } from '$lib/session.svelte';
	import { ui } from '$lib/ui.svelte';
	import Avatar from '$lib/components/Avatar.svelte';
	import Icon, { type IconName } from '$lib/components/Icon.svelte';
	import AppearanceSettings from '$lib/components/settings/AppearanceSettings.svelte';
	import PlaybackSettings from '$lib/components/settings/PlaybackSettings.svelte';
	import StreamingSettings from '$lib/components/settings/StreamingSettings.svelte';
	import PrivacySettings from '$lib/components/settings/PrivacySettings.svelte';
	import ScrobbleSettings from '$lib/components/settings/ScrobbleSettings.svelte';
	import AboutSettings from '$lib/components/settings/AboutSettings.svelte';

	type Cat = 'appearance' | 'quality' | 'playback' | 'friends' | 'scrobbling' | 'about';
	const cats: { id: Cat; label: string; icon: IconName; text: string; group: string }[] = [
		{ id: 'appearance', label: 'Appearance', icon: 'palette', text: 'Theme, full screen and visualizer', group: 'Look and sound' },
		{ id: 'quality', label: 'Sound quality', icon: 'hq', text: 'Quality on Wi-Fi and mobile data', group: 'Look and sound' },
		{ id: 'playback', label: 'Playback', icon: 'tune', text: 'Volume, sleep timer', group: 'Look and sound' },
		{ id: 'friends', label: 'Friends & privacy', icon: 'friends', text: 'Share what you play, autoplay, history', group: 'Together' },
		{ id: 'scrobbling', label: 'Scrobbling', icon: 'radio', text: 'ListenBrainz and Last.fm', group: 'Together' },
		{ id: 'about', label: 'About & account', icon: 'info', text: 'Web player, shortcuts, log out', group: 'Mesic' }
	];
	const groups = [...new Set(cats.map((c) => c.group))];
	/** Old links (?s=streaming) still land on the right page. */
	const ALIAS: Record<string, Cat> = { streaming: 'quality', sound: 'quality', account: 'about' };

	const asked = $derived.by(() => {
		const raw = page.url.searchParams.get('s') || page.url.hash.slice(1);
		const s = ALIAS[raw] ?? raw;
		return cats.some((c) => c.id === s) ? (s as Cat) : null;
	});
	/** Wide always shows a panel; narrow shows the list until a category is picked. */
	const current = $derived<Cat | null>(asked ?? (ui.wide ? 'appearance' : null));
	const cat = $derived(cats.find((c) => c.id === current));
	const user = $derived(session.user);

	$effect(() => persistSettings());

	/** Narrow: Back steps over the history entry the list pushed, else goes to the list. */
	let fromList = false;
	function back() {
		if (fromList) history.back();
		else void goto('/settings', { replaceState: true });
		fromList = false;
	}
	function pick(e: MouseEvent, id: Cat) {
		if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey) return;
		e.preventDefault();
		fromList = !ui.wide && !current;
		void goto(`/settings?s=${id}`, { replaceState: ui.wide, noScroll: ui.wide, keepFocus: ui.wide });
	}
</script>

<svelte:head><title>Mesic · {cat ? cat.label : 'Settings'}</title></svelte:head>

{#snippet account(large: boolean)}
	<a href="/settings?s=about" onclick={(e) => pick(e, 'about')} class="account press group flex items-center gap-4 rounded-lg border border-line {large ? 'p-5' : 'p-4'}">
		{#if user}
			<Avatar name={user.username} size={56} />
		{:else}
			<span class="skeleton h-14 w-14 shrink-0 rounded-full"></span>
		{/if}
		<div class="min-w-0 flex-1">
			<p class="flex items-center gap-2">
				<span class="truncate text-title">{user?.username ?? ' '}</span>
				{#if user?.role === 'admin'}<span class="tag shrink-0 text-accent-strong">Admin</span>{/if}
			</p>
			<p class="mt-1 flex items-center gap-1.5 truncate text-body-sm text-fg-2"><Icon name="server" size={14} class="shrink-0" /><span class="truncate">{session.server ? hostOf(session.server) : ''}</span></p>
		</div>
		<Icon name="chevron" size={20} class="shrink-0 text-fg-3 transition-transform group-hover:translate-x-0.5" />
	</a>
{/snippet}

{#snippet panel(c: Cat)}
	{#if c === 'appearance'}<AppearanceSettings />
	{:else if c === 'quality'}<StreamingSettings />
	{:else if c === 'playback'}<PlaybackSettings />
	{:else if c === 'friends'}<PrivacySettings />
	{:else if c === 'scrobbling'}<ScrobbleSettings />
	{:else}<AboutSettings />{/if}
{/snippet}

{#snippet head(c: (typeof cats)[number])}
	<div class="mb-7 flex items-center gap-4">
		<span class="grid h-12 w-12 shrink-0 place-items-center rounded-md bg-accent-soft text-accent-strong" aria-hidden="true"><Icon name={c.icon} size={26} /></span>
		<div class="min-w-0">
			<h2 class="text-headline">{c.label}</h2>
			<p class="mt-0.5 text-body text-fg-2">{c.text}</p>
		</div>
	</div>
{/snippet}

{#if ui.wide}
	<div class="grid grid-cols-[260px_minmax(0,1fr)] gap-10 pt-8 wide:gap-14">
		<nav aria-label="Settings categories" class="sticky top-8 flex flex-col self-start">
			<h1 class="mb-6 text-headline-lg">Settings</h1>
			<div class="mb-5">{@render account(false)}</div>
			{#each groups as g (g)}
				<p class="mt-4 mb-1.5 px-3 text-overline text-fg-3 uppercase">{g}</p>
				{#each cats.filter((c) => c.group === g) as c (c.id)}
					{@const on = c.id === current}
					<a
						href="/settings?s={c.id}"
						onclick={(e) => pick(e, c.id)}
						aria-current={on ? 'page' : undefined}
						class="rail relative flex h-11 items-center gap-3 rounded-sm px-3 text-body-strong transition-colors {on ? 'on bg-accent-soft text-fg' : 'text-fg-2 hover:bg-fg/5 hover:text-fg'}"
					>
						<Icon name={c.icon} size={20} class={on ? 'text-accent-strong' : ''} />{c.label}
					</a>
				{/each}
			{/each}
		</nav>
		{#if cat}
			<div class="min-w-0 max-w-[680px] pb-6">
				{@render head(cat)}
				{#key cat.id}<div class="panel-in">{@render panel(cat.id)}</div>{/key}
			</div>
		{/if}
	</div>
{:else if cat}
	<div class="pt-3 pb-6">
		<button onclick={back} class="press -ml-2 flex h-10 items-center gap-1 rounded-full pr-3 pl-1.5 text-body-strong text-fg-2 transition-colors hover:text-fg"><Icon name="back" />Settings</button>
		<div class="mt-4">{@render head(cat)}</div>
		{@render panel(cat.id)}
	</div>
{:else}
	<h1 class="pt-6 pb-6 text-headline">Settings</h1>
	<div class="mb-7">{@render account(true)}</div>
	{#each groups as g (g)}
		<section class="mb-7">
			<h2 class="mb-2.5 px-1 text-overline text-fg-2 uppercase">{g}</h2>
			<ul class="list-card">
				{#each cats.filter((c) => c.group === g) as c (c.id)}
					<li>
						<a href="/settings?s={c.id}" onclick={(e) => pick(e, c.id)} class="flex items-center gap-4 px-4 py-3.5 transition-colors active:bg-fg/5">
							<span class="grid h-10 w-10 shrink-0 place-items-center rounded-sm bg-accent-soft text-accent-strong" aria-hidden="true"><Icon name={c.icon} size={22} /></span>
							<span class="min-w-0 flex-1"><span class="block text-body-strong">{c.label}</span><span class="mt-0.5 block truncate text-body-sm text-fg-2">{c.text}</span></span>
							<Icon name="chevron" size={20} class="shrink-0 text-fg-3" />
						</a>
					</li>
				{/each}
			</ul>
		</section>
	{/each}
{/if}

<style>
	.account {
		background:
			radial-gradient(140% 160% at 0% 0%, color-mix(in srgb, var(--m-accent) 22%, transparent), transparent 55%),
			radial-gradient(120% 140% at 100% 100%, color-mix(in srgb, #6b2bd9 18%, transparent), transparent 60%),
			var(--m-raised);
	}
	.rail.on::before {
		content: '';
		position: absolute;
		left: 0;
		top: 12px;
		bottom: 12px;
		width: 3px;
		border-radius: 999px;
		background: var(--m-accent);
	}
	.panel-in {
		animation: m-fade-in var(--dur-medium) var(--ease-emphasized);
	}
	@media (prefers-reduced-motion: reduce) {
		.panel-in {
			animation: none;
		}
	}
</style>
