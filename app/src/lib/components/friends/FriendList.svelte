<script lang="ts">
	// "Your friends": who they are, since when, what they play (when both of you share), Unfriend.
	import { ask } from '$lib/confirm.svelte';
	import { friendreqs } from '$lib/friendreqs.svelte';
	import { sinceLabel, timeAgo } from '$lib/friends';
	import { toast, toastError } from '$lib/toast.svelte';
	import type { FriendActivity, FriendEntry, Id } from '$lib/types';
	import Avatar from '../Avatar.svelte';
	import Menu from '../Menu.svelte';

	let { friends, activity = {} }: { friends: FriendEntry[]; activity?: Record<Id, FriendActivity> } = $props();

	async function unfriend(f: FriendEntry) {
		const ok = await ask({ title: `Remove ${f.username} from your friends?`, message: 'You stop seeing each other’s listening. You can send a new request later.', confirm: 'Remove', danger: true });
		if (!ok) return;
		try {
			await friendreqs.unfriend(f.user_id);
			toast(`${f.username} is no longer your friend`);
		} catch (e) {
			toastError(e);
		}
	}
</script>

<ul class="list-card">
	{#each friends as f (f.user_id)}
		{@const a = activity[f.user_id]}
		<li class="flex items-center gap-3 px-4 py-3">
			<span class="relative shrink-0">
				<Avatar name={f.username} size={44} />
				{#if a?.playing_now}<span class="absolute right-0 bottom-0 h-3 w-3 rounded-full border-2 border-surface bg-accent" aria-hidden="true"></span>{/if}
			</span>
			<div class="min-w-0 flex-1">
				<p class="truncate text-body-strong">{f.username}</p>
				{#if a?.playing_now}
					<p class="truncate text-body-sm font-semibold text-accent-strong">Listening to {a.track.title} · {a.track.artist}</p>
				{:else if a}
					<p class="truncate text-body-sm text-fg-2">Played {a.track.title} · {timeAgo(a.at)}</p>
				{:else}
					<p class="truncate text-body-sm text-fg-2">Friends since {sinceLabel(f.since)}</p>
				{/if}
			</div>
			<Menu items={[{ label: 'Unfriend', icon: 'person-remove', danger: true, onclick: () => void unfriend(f) }]} label="More options for {f.username}" title={f.username} triggerClass="icon-btn icon-btn-sm" />
		</li>
	{/each}
</ul>
