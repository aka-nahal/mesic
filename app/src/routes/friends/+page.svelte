<script lang="ts">
	// Friends: what other people on this server who share their listening play now and played
	// recently. There is no follow list: sharing is the opt-in, both ways.
	import { goto } from '$app/navigation';
	import { api } from '$lib/api';
	import { friendActivity, privacy, setPrivacy } from '$lib/social';
	import { sharingOff, timeAgo, tintFor } from '$lib/friends';
	import { pollVisible } from '$lib/poll';
	import { playback } from '$lib/playback.svelte';
	import { group } from '$lib/group.svelte';
	import { hostOf } from '$lib/serverurl';
	import { isTauri } from '$lib/platform';
	import { toastError } from '$lib/toast.svelte';
	import { ui } from '$lib/ui.svelte';
	import type { FriendActivity, Session } from '$lib/types';
	import Cover from '$lib/components/Cover.svelte';
	import Icon from '$lib/components/Icon.svelte';

	let items = $state<FriendActivity[] | null>(null);
	let off = $state(false);
	let failed = $state(false);
	let share = $state<boolean | null>(null);
	let session = $state<Session | null>(null);

	function load() {
		return friendActivity()
			.then((x) => {
				items = x;
				off = failed = false;
			})
			.catch((e) => {
				off = sharingOff(e);
				failed = !off;
			});
	}
	$effect(() => pollVisible(() => void load(), 60_000));
	$effect(() => {
		privacy().then((p) => (share = p.share_activity)).catch(() => {});
		api.session().then((s) => (session = s)).catch(() => {});
	});

	async function toggleShare(on: boolean) {
		share = on;
		try {
			share = (await setPrivacy({ share_activity: on })).share_activity;
			await load();
		} catch (e) {
			share = !on;
			toastError(e);
		}
	}

	const now = $derived((items ?? []).filter((f) => f.playing_now));
	const recent = $derived((items ?? []).filter((f) => !f.playing_now));
	const host = $derived(session ? hostOf(session.server) : 'this server');

	function listenTogether() {
		if (group.active) return void goto('/group');
		const ids = [...new Set((items ?? []).map((f) => f.track.id))].slice(0, 50);
		ui.startGroup = { trackIds: ids, title: ids.length ? "what your friends are playing" : 'an empty queue (add songs once it starts)', mode: 'listen_together' };
	}
</script>

<svelte:head><title>Friends · Mesic</title></svelte:head>

{#snippet sharing()}
	<aside class="space-y-4" aria-label="Your sharing">
	<div class="rounded-card bg-white p-5 shadow-pink">
		<div class="flex items-center gap-3">
			<span class="grid h-12 w-12 shrink-0 place-items-center rounded-full bg-gradient-to-br from-hot to-primary text-xl font-black text-white uppercase" aria-hidden="true">{session?.user.username.slice(0, 1) ?? ''}</span>
			<div class="min-w-0 flex-1">
				<p class="font-bold">{share ? "You're sharing" : share === false ? "You're not sharing" : 'Your sharing'}</p>
				<p class="text-sm text-muted">{share ? 'Friends see what you play' : 'Friends can’t see what you play'}</p>
			</div>
			<input type="checkbox" role="switch" class="switch" aria-label="Share what I'm playing" checked={!!share} disabled={share === null} onchange={(e) => toggleShare(e.currentTarget.checked)} />
		</div>
	</div>
	{#if ui.wide}
		<div class="rounded-card bg-mist p-5 text-sm text-muted">
			<p class="mb-1 font-bold text-ink">How friends work</p>
			Everyone on this server who turns on sharing sees each other here. Tap a song to play it yourself{isTauri ? ', or start a group session to listen at the same time' : ''}.
		</div>
	{/if}
</aside>
{/snippet}

<div class="mt-6 mb-6 flex flex-wrap items-end justify-between gap-4">
	<div>
		<h1 class="h-display text-4xl lg:text-5xl">Friends</h1>
		<p class="mt-2 text-muted">People on {host} who share what they play.</p>
	</div>
	{#if isTauri && session}
		<button onclick={listenTogether} class="pill pill-primary px-5 py-2.5 shadow-pink"><Icon name="group" size={20} />{group.active ? 'Open group session' : 'Listen together'}</button>
	{/if}
</div>

<div class="grid gap-6 {ui.wide ? 'grid-cols-[minmax(0,1fr)_20rem]' : ''}">
	{#if !ui.wide}{@render sharing()}{/if}
	<div class="min-w-0">
		{#if off}
			<div class="rounded-card bg-white p-6 text-center shadow-pink" role="status">
				<span class="mx-auto grid h-16 w-16 place-items-center rounded-full bg-tint text-sea"><Icon name="lock" size={30} /></span>
				<h2 class="mt-4 text-2xl font-black tracking-tight">Sharing is off</h2>
				<p class="mx-auto mt-2 max-w-md text-muted">Friend activity is a two-way street: you see what others play once you share what you play too. Turn on sharing to see your friends here.</p>
				<button onclick={() => toggleShare(true)} class="pill pill-primary mt-5 px-6 py-3">Turn on sharing</button>
			</div>
		{:else if failed && !items}
			<div class="rounded-card bg-white p-6 text-center shadow-pink" role="alert">
				<h2 class="text-xl font-extrabold">Couldn't load friend activity</h2>
				<button onclick={load} class="pill pill-ghost mt-4 px-5 py-2">Try again</button>
			</div>
		{:else if !items}
			<p class="text-muted">Loading…</p>
		{:else if !items.length}
			<div class="rounded-card bg-white p-8 text-center shadow-pink">
				<span class="mx-auto grid h-16 w-16 place-items-center rounded-full bg-tint text-sea"><Icon name="friends" size={32} /></span>
				<h2 class="mt-4 text-2xl font-black tracking-tight">No one's sharing yet</h2>
				<p class="mx-auto mt-2 max-w-md text-muted">Friends are the other people on {host} who turned on <b>Share what I'm playing</b>. When they do, what they play shows up here. Ask them to switch it on in Settings → Friends &amp; privacy.</p>
			</div>
		{:else}
			{#if now.length}
				<section class="mb-8" aria-labelledby="fr-now">
					<h2 id="fr-now" class="mb-3 flex items-center gap-2 text-xl font-extrabold tracking-tight"><span class="live h-2.5 w-2.5 rounded-full bg-primary"></span>Listening now</h2>
					<ul class="grid grid-cols-[repeat(auto-fill,minmax(min(100%,17rem),1fr))] gap-3">
						{#each now as f (f.user_id)}
							<li class="relative flex flex-col overflow-hidden rounded-card bg-white shadow-pink">
								<button onclick={() => playback.playTracks([f.track])} aria-label="Play {f.track.title}, {f.username} is listening" class="flex items-center gap-3 p-3 text-left transition-colors hover:bg-frost">
									<Cover id={f.track.cover_id} size={160} class="h-16 w-16 shrink-0 shadow-pink" />
									<span class="min-w-0 flex-1">
										<span class="flex items-center gap-2"><span class="grid h-6 w-6 shrink-0 place-items-center rounded-full text-[11px] font-black uppercase {tintFor(f.username)}" aria-hidden="true">{f.username.slice(0, 1)}</span><span class="truncate text-sm font-bold">{f.username}</span></span>
										<span class="mt-1 block truncate font-bold">{f.track.title}</span>
									</span>
									<span class="grid h-9 w-9 shrink-0 place-items-center rounded-full bg-primary text-white" aria-hidden="true"><Icon name="play" size={20} /></span>
								</button>
								<a href="/artist/{f.track.artist_id}" class="block truncate border-t border-line px-3 py-2 text-xs font-semibold text-pink-text hover:text-sea">{f.track.artist}</a>
							</li>
						{/each}
					</ul>
				</section>
			{/if}
			{#if recent.length}
				<section aria-labelledby="fr-recent">
					<h2 id="fr-recent" class="mb-3 text-xl font-extrabold tracking-tight">Recently</h2>
					<ul class="list-card overflow-hidden">
						{#each recent as f (f.user_id)}
							<li class="flex items-center gap-3 px-3 py-2.5">
								<span class="grid h-9 w-9 shrink-0 place-items-center rounded-full text-sm font-black uppercase {tintFor(f.username)}" aria-hidden="true">{f.username.slice(0, 1)}</span>
								<button onclick={() => playback.playTracks([f.track])} aria-label="Play {f.track.title}, {f.username} played it" class="flex min-w-0 flex-1 items-center gap-3 rounded-xl text-left">
									<Cover id={f.track.cover_id} size={96} class="h-11 w-11 shrink-0" />
									<span class="min-w-0 flex-1">
										<span class="block truncate text-sm"><span class="font-bold">{f.username}</span> · {f.track.title}</span>
										<span class="block truncate text-xs text-muted">{timeAgo(f.at)}</span>
									</span>
								</button>
								<a href="/artist/{f.track.artist_id}" class="hidden max-w-[12rem] shrink-0 truncate text-xs font-semibold text-pink-text hover:text-sea sm:block">{f.track.artist}</a>
							</li>
						{/each}
					</ul>
				</section>
			{/if}
		{/if}
	</div>
	{#if ui.wide}{@render sharing()}{/if}
</div>

<style>
	.live {
		animation: live 1.6s ease-in-out infinite;
	}
	@keyframes live {
		50% { opacity: 0.35; }
	}
	@media (prefers-reduced-motion: reduce) {
		.live { animation: none; }
	}
</style>
