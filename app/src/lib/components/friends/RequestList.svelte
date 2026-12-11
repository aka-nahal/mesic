<script lang="ts">
	// Friend requests: waiting on you (Accept / Decline) and the ones you sent (Cancel).
	import { friendreqs } from '$lib/friendreqs.svelte';
	import { timeAgo } from '$lib/friends';
	import { toast, toastError } from '$lib/toast.svelte';
	import type { FriendEntry, Id } from '$lib/types';
	import Avatar from '../Avatar.svelte';

	let { incoming, outgoing }: { incoming: FriendEntry[]; outgoing: FriendEntry[] } = $props();
	let busy = $state<Record<Id, boolean>>({});

	async function act(f: FriendEntry, kind: 'accept' | 'decline' | 'cancel') {
		busy[f.user_id] = true;
		try {
			await friendreqs[kind](f.user_id);
			if (kind === 'accept') toast(`You and ${f.username} are now friends`, 'success');
			else if (kind === 'cancel') toast(`Request to ${f.username} cancelled`);
		} catch (e) {
			toastError(e);
		} finally {
			busy[f.user_id] = false;
		}
	}
</script>

<section aria-labelledby="req-h">
	<h2 id="req-h" class="mb-3 flex items-center gap-2 text-title-lg">
		Requests
		{#if incoming.length}<span class="grid h-6 min-w-6 place-items-center rounded-full bg-accent px-1.5 text-[12px] font-extrabold text-on-accent">{incoming.length}</span>{/if}
	</h2>
	<ul class="list-card">
		{#each incoming as f (`in-${f.user_id}`)}
			<li class="flex flex-wrap items-center gap-3 px-4 py-3">
				<Avatar name={f.username} size={40} />
				<div class="min-w-0 flex-1">
					<p class="truncate text-body-strong">{f.username}</p>
					<p class="truncate text-body-sm text-fg-2">wants to be friends · {timeAgo(f.since)}</p>
				</div>
				<div class="flex gap-2">
					<button class="btn btn-primary h-9 px-4" disabled={busy[f.user_id]} onclick={() => act(f, 'accept')} aria-label="Accept {f.username}">Accept</button>
					<button class="btn btn-secondary h-9 px-4" disabled={busy[f.user_id]} onclick={() => act(f, 'decline')} aria-label="Decline {f.username}">Decline</button>
				</div>
			</li>
		{/each}
		{#each outgoing as f (`out-${f.user_id}`)}
			<li class="flex flex-wrap items-center gap-3 px-4 py-3">
				<Avatar name={f.username} size={40} />
				<div class="min-w-0 flex-1">
					<p class="truncate text-body-strong">{f.username}</p>
					<p class="truncate text-body-sm text-fg-2">Requested · {timeAgo(f.since)}</p>
				</div>
				<button class="btn btn-ghost h-9 px-4" disabled={busy[f.user_id]} onclick={() => act(f, 'cancel')} aria-label="Cancel request to {f.username}">Cancel</button>
			</li>
		{/each}
	</ul>
</section>
