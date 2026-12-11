<script lang="ts">
	// Friends: requests by username, the people you are friends with, and what they play now and
	// played recently (when both of you share your listening).
	import { friendActivity, privacy, setPrivacy } from '$lib/social';
	import { sharingOff, timeAgo } from '$lib/friends';
	import { friendreqs } from '$lib/friendreqs.svelte';
	import { pollVisible } from '$lib/poll';
	import { playback } from '$lib/playback.svelte';
	import { hostOf, session } from '$lib/session.svelte';
	import { toastError } from '$lib/toast.svelte';
	import { ui } from '$lib/ui.svelte';
	import type { FriendActivity, Id } from '$lib/types';
	import AddFriend from '$lib/components/friends/AddFriend.svelte';
	import FriendList from '$lib/components/friends/FriendList.svelte';
	import ListeningCard from '$lib/components/friends/ListeningCard.svelte';
	import RequestList from '$lib/components/friends/RequestList.svelte';
	import Avatar from '$lib/components/Avatar.svelte';
	import Cover from '$lib/components/Cover.svelte';
	import EmptyState from '$lib/components/EmptyState.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import PageHeader from '$lib/components/PageHeader.svelte';
	import Skeleton from '$lib/components/Skeleton.svelte';

	let items = $state<FriendActivity[] | null>(null);
	let fetchedAt = $state(0);
	let off = $state(false);
	let failed = $state(false);
	let share = $state<boolean | null>(null);

	function load() {
		return friendActivity()
			.then((x) => {
				items = x;
				fetchedAt = performance.now();
				off = failed = false;
			})
			.catch((e) => {
				off = sharingOff(e);
				failed = !off;
			});
	}
	$effect(() => pollVisible(() => void load(), 60_000));
	$effect(() => {
		void friendreqs.refresh();
		privacy()
			.then((p) => (share = p.share_activity))
			.catch(() => {});
	});
	// A new friend shows up in the activity at once.
	let knownFriends = -1;
	$effect(() => {
		const n = friendreqs.overview?.friends.length ?? -1;
		if (n < 0) return;
		if (knownFriends >= 0 && n !== knownFriends) void load();
		knownFriends = n;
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

	const overview = $derived(friendreqs.overview);
	const friends = $derived(overview?.friends ?? []);
	const incoming = $derived(overview?.incoming ?? []);
	const outgoing = $derived(overview?.outgoing ?? []);
	const now = $derived((items ?? []).filter((f) => f.playing_now));
	const recent = $derived((items ?? []).filter((f) => !f.playing_now));
	const byUser = $derived(Object.fromEntries((items ?? []).map((f) => [f.user_id, f])) as Record<Id, FriendActivity>);
	const host = $derived(session.server ? hostOf(session.server) : 'this server');
	const from = { kind: 'friends', title: 'Friends', href: '/friends' } as const;
</script>

<svelte:head><title>Friends · Mesic</title></svelte:head>

{#snippet aside()}
	<aside class="flex flex-col gap-4" aria-label="Your sharing">
		<div class="card overflow-hidden">
			<label class="flex cursor-pointer items-center gap-4 p-5">
				<span class="grid h-11 w-11 shrink-0 place-items-center rounded-full {share ? 'bg-accent text-on-accent' : 'bg-high text-fg-2'} transition-colors">
					<Icon name={share ? 'radio' : 'lock'} size={22} />
				</span>
				<span class="min-w-0 flex-1">
					<span class="block text-body-strong">Share what I’m playing</span>
					<span class="block text-body-sm text-fg-2">{share ? 'Friends see your song while you play and for 15 minutes after.' : share === false ? 'Friends can’t see what you play.' : 'Loading…'}</span>
				</span>
				<input type="checkbox" role="switch" class="switch" aria-label="Share what I'm playing" checked={!!share} disabled={share === null} onchange={(e) => toggleShare(e.currentTarget.checked)} />
			</label>
			{#if overview}
				<div class="flex border-t border-line text-center">
					<div class="flex-1 px-3 py-3"><p class="text-title-lg">{friends.length}</p><p class="text-caption text-fg-2">{friends.length === 1 ? 'friend' : 'friends'}</p></div>
					<div class="flex-1 border-l border-line px-3 py-3"><p class="text-title-lg {now.length ? 'text-accent-strong' : ''}">{now.length}</p><p class="text-caption text-fg-2">listening now</p></div>
					<div class="flex-1 border-l border-line px-3 py-3"><p class="text-title-lg">{incoming.length + outgoing.length}</p><p class="text-caption text-fg-2">{incoming.length + outgoing.length === 1 ? 'request' : 'requests'}</p></div>
				</div>
			{/if}
		</div>
		{#if ui.wide}
			<div class="rounded-lg bg-fg/[0.04] p-5">
				<p class="flex items-center gap-2 text-body-strong"><Icon name="info" size={18} class="text-fg-2" />How friends work</p>
				<p class="mt-2 text-body-sm text-fg-2">Add people by username. Once they accept, you see each other’s listening when you both share it.</p>
			</div>
		{/if}
	</aside>
{/snippet}

<PageHeader title="Friends" caption="People on {host} you listen with." avatar />

<div class="grid gap-8 pb-10 {ui.wide ? 'grid-cols-[minmax(0,1fr)_320px] items-start' : ''}">
	{#if !ui.wide}{@render aside()}{/if}
	<div class="flex min-w-0 flex-col gap-10">
		<AddFriend />

		{#if incoming.length || outgoing.length}
			<RequestList {incoming} {outgoing} />
		{/if}

		<!-- Activity: needs your own sharing on (the server answers 403 otherwise). -->
		{#if off}
			<div class="card">
				<EmptyState icon="lock" title="Sharing is off" body="Friend activity goes both ways: you see what friends play once you share what you play too.">
					{#snippet action()}<button onclick={() => toggleShare(true)} class="btn btn-primary"><Icon name="radio" size={18} />Turn on sharing</button>{/snippet}
				</EmptyState>
			</div>
		{:else if failed && !items}
			<div class="card">
				<EmptyState icon="error" title="Couldn’t load friend activity" body="Check your connection and try again.">
					{#snippet action()}<button onclick={load} class="btn btn-secondary"><Icon name="refresh" size={18} />Try again</button>{/snippet}
				</EmptyState>
			</div>
		{:else if items === null}
			<Skeleton kind="rows" count={3} />
		{:else if friends.length}
			<section aria-labelledby="fr-now">
				<h2 id="fr-now" class="mb-3 flex items-center gap-2.5 text-title-lg">
					<span class="live shell-anim h-2.5 w-2.5 rounded-full {now.length ? 'bg-accent' : 'bg-fg-3'}" aria-hidden="true"></span>Listening now
					{#if now.length}<span class="text-fg-3">{now.length}</span>{/if}
				</h2>
				{#if now.length}
					<ul class="grid grid-cols-[repeat(auto-fill,minmax(min(100%,20rem),1fr))] gap-3">
						{#each now as f (f.user_id)}<li><ListeningCard {f} {fetchedAt} /></li>{/each}
					</ul>
				{:else}
					<p class="rounded-lg bg-fg/[0.04] px-5 py-4 text-body-sm text-fg-2">None of your friends are listening right now. Songs they play show up here as they happen.</p>
				{/if}
			</section>
			{#if recent.length}
				<section aria-labelledby="fr-recent">
					<h2 id="fr-recent" class="mb-3 text-title-lg">Recently</h2>
					<ul class="flex flex-col">
						{#each recent as f (f.user_id)}
							<li class="group flex items-center gap-3 rounded-sm px-2 py-2 transition-colors hover:bg-fg/6">
								<button onclick={() => playback.playTracks([f.track], 0, false, from)} aria-label="Play {f.track.title}, {f.username} played it" class="flex min-w-0 flex-1 items-center gap-3 text-left">
									<span class="relative shrink-0">
										<Cover id={f.track.cover_id} size={96} radius="art-sm" class="h-12 w-12" />
										<span class="absolute inset-0 grid place-items-center rounded-art-sm bg-black/45 text-white opacity-0 transition-opacity group-hover:opacity-100" aria-hidden="true"><Icon name="play" size={22} /></span>
									</span>
									<span class="min-w-0 flex-1">
										<span class="block truncate text-body-strong">{f.track.title}</span>
										<span class="flex items-center gap-1.5 truncate text-body-sm text-fg-2"><Avatar name={f.username} size={18} /><span class="truncate">{f.username} · {timeAgo(f.at)}</span></span>
									</span>
								</button>
								<a href="/artist/{f.track.artist_id}" class="hidden max-w-[14rem] shrink-0 truncate text-body-sm text-fg-2 hover:text-fg hover:underline sm:block">{f.track.artist}</a>
							</li>
						{/each}
					</ul>
				</section>
			{/if}
		{/if}

		<section aria-labelledby="fr-list">
			<h2 id="fr-list" class="mb-3 text-title-lg">Your friends</h2>
			{#if !overview}
				<Skeleton kind="rows" count={3} />
			{:else if friends.length}
				<FriendList {friends} activity={byUser} />
			{:else}
				<div class="card">
					<EmptyState icon="friends" title="No friends yet" body="Add someone by their username above. When they accept, they show up here." />
				</div>
			{/if}
		</section>
	</div>
	{#if ui.wide}{@render aside()}{/if}
</div>

<style>
	.live {
		animation: m-pulse 1.6s ease-in-out infinite;
	}
	@media (prefers-reduced-motion: reduce) {
		.live {
			animation: none;
		}
	}
</style>
