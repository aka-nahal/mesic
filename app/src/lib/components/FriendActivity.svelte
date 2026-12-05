<script lang="ts">
	// Home: a few friends' current and recent songs, with "See all" → /friends.
	import { friendActivity } from '$lib/social';
	import { sharingOff, timeAgo, tintFor } from '$lib/friends';
	import { pollVisible } from '$lib/poll';
	import type { FriendActivity } from '$lib/types';
	import { playback } from '$lib/playback.svelte';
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
						if (off) items = [];
					}),
			60_000
		)
	);
	const shown = $derived((items ?? []).slice(0, 4));
</script>

<section class="mb-6" aria-labelledby="friends-title">
	<div class="mb-2 flex items-end justify-between gap-3">
		<h2 id="friends-title" class="text-xl font-extrabold tracking-tight">Friend activity</h2>
		<a href="/friends" class="rounded-full px-3 py-1 text-sm font-bold text-pink-text transition-colors hover:bg-mist hover:text-sea">See all</a>
	</div>
	{#if shown.length}
		<ul class="list-card overflow-hidden">
			{#each shown as f (f.user_id)}
				<li>
					<button class="flex w-full items-center gap-3 px-3 py-2.5 text-left transition-colors hover:bg-frost" onclick={() => playback.playTracks([f.track])} aria-label="Play {f.track.title}, {f.username} is listening">
						<span class="relative shrink-0">
							<Cover id={f.track.cover_id} size={96} class="h-11 w-11" />
							<span class="absolute -right-1.5 -bottom-1.5 grid h-6 w-6 place-items-center rounded-full border-2 border-white text-[11px] font-black uppercase {tintFor(f.username)}" aria-hidden="true">{f.username.slice(0, 1)}</span>
						</span>
						<span class="min-w-0 flex-1">
							<span class="block truncate text-sm"><span class="font-bold">{f.username}</span> · {f.track.title}</span>
							<span class="block truncate text-xs text-muted">{f.track.artist}</span>
						</span>
						<span class="shrink-0 text-xs font-semibold {f.playing_now ? 'text-pink-text' : 'text-muted'}">{f.playing_now ? '● Now' : timeAgo(f.at)}</span>
					</button>
				</li>
			{/each}
		</ul>
	{:else if items || off}
		<a href="/friends" class="flex items-center gap-3 rounded-card bg-white px-4 py-3 shadow-pink transition-colors hover:bg-frost">
			<span class="grid h-10 w-10 shrink-0 place-items-center rounded-2xl bg-tint text-sea"><Icon name="friends" size={22} /></span>
			<span class="min-w-0 flex-1 text-sm"><span class="block font-bold">{off ? 'Turn on sharing to see friends' : 'No one is sharing right now'}</span><span class="block text-muted">{off ? 'Friends see each other once both share what they play' : 'See who listens on this server'}</span></span>
			<Icon name="chevron" class="text-pink-text" />
		</a>
	{/if}
</section>
