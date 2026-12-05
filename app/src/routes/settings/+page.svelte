<script lang="ts">
	// Settings, by category. Wide: category list on the left, the chosen panel on the right.
	// Narrow: the list as grouped cards; a category opens as its own screen (Back returns).
	// The category lives in the URL (/settings?s=playback) so links and Back work.
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { persistSettings } from '$lib/settings.svelte';
	import { downloads } from '$lib/downloads.svelte';
	import { hostOf } from '$lib/serverurl';
	import { isTauri } from '$lib/platform';
	import { ui } from '$lib/ui.svelte';
	import type { Session } from '$lib/types';
	import Icon from '$lib/components/Icon.svelte';
	import PlaybackSettings from '$lib/components/settings/PlaybackSettings.svelte';
	import StreamingSettings from '$lib/components/settings/StreamingSettings.svelte';
	import GroupPlaySettings from '$lib/components/settings/GroupPlaySettings.svelte';
	import PrivacySettings from '$lib/components/settings/PrivacySettings.svelte';
	import ScrobbleSettings from '$lib/components/settings/ScrobbleSettings.svelte';
	import AboutSettings from '$lib/components/settings/AboutSettings.svelte';

	type Cat = 'playback' | 'streaming' | 'group' | 'friends' | 'scrobbling' | 'about';
	const hasDownloads = $derived(!!downloads.status?.settings);
	const cats = $derived(
		[
			{ id: 'playback', label: 'Playback', icon: 'tune', text: 'Volume, crossfade, equalizer, sleep timer', group: 'Listening' },
			{ id: 'streaming', label: hasDownloads ? 'Streaming & downloads' : 'Streaming', icon: 'download', text: hasDownloads ? 'Quality, offline downloads, storage' : 'Quality on Wi-Fi and mobile data', group: 'Listening' },
			...(isTauri ? [{ id: 'group', label: 'Group play', icon: 'group', text: 'Sync latency and calibration', group: 'Together' }] : []),
			{ id: 'friends', label: 'Friends & privacy', icon: 'friends', text: "Share what you play, autoplay, history", group: 'Together' },
			{ id: 'scrobbling', label: 'Scrobbling', icon: 'radio', text: 'ListenBrainz and Last.fm', group: 'Together' },
			{ id: 'about', label: 'About & account', icon: 'info', text: 'Version, updates, log out', group: 'Mesic' }
		] as { id: Cat; label: string; icon: 'tune' | 'download' | 'group' | 'friends' | 'radio' | 'info'; text: string; group: string }[]
	);
	const groups = $derived([...new Set(cats.map((c) => c.group))]);

	const asked = $derived.by(() => {
		if (page.url.searchParams.has('lastfm_token')) return 'scrobbling';
		const s = page.url.searchParams.get('s') || page.url.hash.slice(1);
		return cats.some((c) => c.id === s) ? (s as Cat) : null;
	});
	/** Wide always shows a panel; narrow shows the list until a category is picked. */
	const current = $derived<Cat | null>(asked ?? (ui.wide ? 'playback' : null));
	const cat = $derived(cats.find((c) => c.id === current));

	let session = $state<Session | null>(null);
	$effect(() => {
		api.session().then((s) => (session = s)).catch(() => {});
	});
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

{#snippet account()}
	<div class="flex items-center gap-4 rounded-card bg-white p-4 shadow-pink sm:p-5">
		<span class="grid h-14 w-14 shrink-0 place-items-center rounded-full bg-gradient-to-br from-hot to-primary text-2xl font-black text-white uppercase shadow-pink" aria-hidden="true">{session?.user.username.slice(0, 1) ?? ''}</span>
		<div class="min-w-0 flex-1">
			<p class="flex items-center gap-2 text-lg font-extrabold tracking-tight"><span class="truncate">{session?.user.username ?? ' '}</span>{#if session?.user.role === 'admin'}<span class="shrink-0 rounded-full bg-tint px-2 py-0.5 text-[11px] font-bold tracking-normal text-sea">Admin</span>{/if}</p>
			<p class="flex items-center gap-1 truncate text-sm text-muted"><Icon name="server" size={14} class="shrink-0 text-pink-text" />{session ? hostOf(session.server) : ''}</p>
		</div>
	</div>
{/snippet}

{#snippet panel(c: Cat)}
	{#if c === 'playback'}<PlaybackSettings />
	{:else if c === 'streaming'}<StreamingSettings />
	{:else if c === 'group'}<GroupPlaySettings />
	{:else if c === 'friends'}<PrivacySettings />
	{:else if c === 'scrobbling'}<ScrobbleSettings />
	{:else}<AboutSettings />{/if}
{/snippet}

{#if ui.wide}
	<h1 class="h-display mt-6 mb-5 text-4xl lg:text-5xl">Settings</h1>
	<div class="grid grid-cols-[15rem_minmax(0,1fr)] gap-8 xl:grid-cols-[17rem_minmax(0,1fr)]">
		<nav aria-label="Settings categories" class="sticky top-4 flex flex-col gap-1 self-start">
			<div class="mb-4">{@render account()}</div>
			{#each cats as c (c.id)}
				{@const on = c.id === current}
				<a href="/settings?s={c.id}" onclick={(e) => pick(e, c.id)} aria-current={on ? 'page' : undefined} class="flex items-center gap-3 rounded-full px-4 py-2.5 font-bold transition-colors {on ? 'bg-primary text-white shadow-pink' : 'text-ink hover:bg-mist hover:text-sea'}">
					<Icon name={c.icon} size={20} />{c.label}
				</a>
			{/each}
		</nav>
		{#if cat}
			<div class="min-w-0 max-w-2xl">
				<h2 class="mb-1 text-3xl font-black tracking-[-0.03em]">{cat.label}</h2>
				<p class="mb-5 text-muted">{cat.text}</p>
				{#key cat.id}{@render panel(cat.id)}{/key}
			</div>
		{/if}
	</div>
{:else if cat}
	<div class="mt-4 mb-5">
		<button onclick={back} class="-ml-2 flex items-center gap-1 rounded-full py-1.5 pr-3 pl-1.5 font-bold text-pink-text transition-colors hover:bg-mist"><Icon name="back" />Settings</button>
		<h1 class="h-display mt-3 text-4xl">{cat.label}</h1>
		<p class="mt-1 text-sm text-muted">{cat.text}</p>
	</div>
	{@render panel(cat.id)}
{:else}
	<h1 class="h-display mt-6 mb-5 text-4xl">Settings</h1>
	<div class="mb-6">{@render account()}</div>
	{#each groups as g (g)}
		<section class="mb-6">
			<h2 class="eyebrow mb-2 px-1">{g}</h2>
			<ul class="list-card overflow-hidden">
				{#each cats.filter((c) => c.group === g) as c (c.id)}
					<li>
						<a href="/settings?s={c.id}" onclick={(e) => pick(e, c.id)} class="flex items-center gap-3 px-4 py-3.5 transition-colors hover:bg-frost active:bg-mist">
							<span class="grid h-10 w-10 shrink-0 place-items-center rounded-2xl bg-tint text-sea"><Icon name={c.icon} size={22} /></span>
							<span class="min-w-0 flex-1"><span class="block font-bold">{c.label}</span><span class="block truncate text-sm text-muted">{c.text}</span></span>
							<Icon name="chevron" class="shrink-0 text-pink-text" />
						</a>
					</li>
				{/each}
			</ul>
		</section>
	{/each}
{/if}
