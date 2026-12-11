<script lang="ts">
	// Home: what friends are playing now or played last (up to four cards), "See all" → /friends.
	// Hidden when there is nothing to show; with sharing off but friends to see, a nudge instead.
	import { friendActivity } from '$lib/social';
	import { sharingOff, timeAgo } from '$lib/friends';
	import { friendreqs } from '$lib/friendreqs.svelte';
	import { pollVisible } from '$lib/poll';
	import type { FriendActivity } from '$lib/types';
	import { playback } from '$lib/playback.svelte';
	import Avatar from './Avatar.svelte';
	import Cover from './Cover.svelte';
	import Icon from './Icon.svelte';

	let items = $state<FriendActivity[] | null>(null);
	let off = $state(false);
	$effect(() =>
		pollVisible(
			() =>
				friendActivity()
					.then((x) => ((items = x), (off = false)))
					.catch((e) => {
						off = sharingOff(e);
						items = [];
					}),
			60_000
		)
	);
	const shown = $derived((items ?? []).slice(0, 4));
	const hasFriends = $derived((friendreqs.overview?.friends.length ?? 0) > 0);
	const play = (f: FriendActivity) => playback.playTracks([f.track], 0, false, { kind: 'friends', title: `${f.username}'s listening`, href: '/friends' });
</script>

{#if shown.length || (off && hasFriends)}
	<section aria-labelledby="friends-title">
		<div class="mb-4 flex items-end gap-3">
			<div class="min-w-0 flex-1">
				<p class="eyebrow mb-1">Friends</p>
				<h2 id="friends-title" class="truncate text-title-lg">What friends are playing</h2>
			</div>
			<a href="/friends" class="shrink-0 text-label text-fg-2 hover:text-fg hover:underline">See all</a>
		</div>
		{#if shown.length}
			<ul class="grid grid-cols-1 gap-2 sm:grid-cols-2 xl:grid-cols-4">
				{#each shown as f (f.user_id)}
					<li>
						<button type="button" class="press group flex w-full items-center gap-3 rounded-md bg-fg/6 p-2.5 text-left transition-colors duration-[160ms] hover:bg-fg/10" onclick={() => play(f)} aria-label="Play {f.track.title} by {f.track.artist}, {f.playing_now ? `${f.username} is listening now` : `${f.username} played it ${timeAgo(f.at)}`}">
							<span class="relative shrink-0">
								<Cover id={f.track.cover_id} size={128} radius="art-sm" class="h-14 w-14" />
								<span class="absolute -right-1.5 -bottom-1.5 rounded-full ring-2 ring-surface"><Avatar name={f.username} size={24} /></span>
							</span>
							<span class="min-w-0 flex-1">
								<span class="flex items-center gap-1.5 text-caption text-fg-2">
									<span class="truncate font-semibold text-fg">{f.username}</span>
									{#if f.playing_now}
										<span class="shell-anim live h-1.5 w-1.5 shrink-0 rounded-full bg-accent" aria-hidden="true"></span><span class="shrink-0 font-semibold text-accent-strong">now</span>
									{:else}
										<span class="shrink-0">· {timeAgo(f.at)}</span>
									{/if}
								</span>
								<span class="mt-0.5 block truncate text-body-strong">{f.track.title}</span>
								<span class="block truncate text-body-sm text-fg-2">{f.track.artist}</span>
							</span>
						</button>
					</li>
				{/each}
			</ul>
		{:else}
			<a href="/settings?s=friends" class="press flex items-center gap-3 rounded-md bg-fg/6 px-4 py-3 transition-colors hover:bg-fg/10">
				<span class="grid h-10 w-10 shrink-0 place-items-center rounded-full bg-accent-soft text-accent-strong"><Icon name="friends" size={22} /></span>
				<span class="min-w-0 flex-1"><span class="block text-body-strong">Turn on sharing to see friends</span><span class="block text-body-sm text-fg-2">You see each other's listening once you both share it.</span></span>
				<Icon name="chevron-right" class="text-fg-3" />
			</a>
		{/if}
	</section>
{/if}

<style>
	.live {
		animation: m-pulse 1.6s var(--ease-standard) infinite;
	}
	@media (prefers-reduced-motion: reduce) {
		.live {
			animation: none;
		}
	}
</style>
