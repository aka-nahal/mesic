<script lang="ts">
	// "Add a friend": send a request by username. A request they had already sent you is accepted.
	import { alreadyFriends, friendreqs, friendRequestError, requestSentText } from '$lib/friendreqs.svelte';
	import { toast } from '$lib/toast.svelte';
	import Icon from '../Icon.svelte';

	let { class: cls = '' }: { class?: string } = $props();
	let name = $state('');
	let error = $state('');
	let busy = $state(false);

	async function send(e: SubmitEvent) {
		e.preventDefault();
		const u = name.trim();
		if (!u || busy) return;
		error = '';
		const friend = alreadyFriends(friendreqs.overview, u);
		if (friend) {
			error = `You and ${friend.username} are already friends.`;
			return;
		}
		busy = true;
		const before = friendreqs.overview;
		try {
			const r = await friendreqs.sendRequest(u);
			name = '';
			toast(requestSentText(before, r), 'success');
		} catch (err) {
			error = friendRequestError(err, u);
		} finally {
			busy = false;
		}
	}
</script>

<section class="card relative overflow-hidden p-5 {cls}" aria-labelledby="add-friend-h">
	<div class="pointer-events-none absolute -top-20 -right-16 h-48 w-48 rounded-full bg-accent/15 blur-3xl" aria-hidden="true"></div>
	<div class="relative flex items-start gap-4">
		<span class="grid h-11 w-11 shrink-0 place-items-center rounded-full bg-accent-soft text-accent-strong"><Icon name="person-add" size={22} /></span>
		<div class="min-w-0 flex-1">
			<h2 id="add-friend-h" class="text-title">Add a friend</h2>
			<p class="mt-0.5 text-body-sm text-fg-2">Send a request by username. Once they accept, you can see each other’s listening.</p>
			<form onsubmit={send} class="mt-4 flex flex-wrap gap-2" novalidate>
				<label for="friend-name" class="sr-only">Username</label>
				<div class="relative min-w-0 flex-1 basis-52">
					<Icon name="person" size={20} class="pointer-events-none absolute top-1/2 left-4 -translate-y-1/2 text-fg-3" />
					<input
						id="friend-name"
						bind:value={name}
						oninput={() => (error = '')}
						placeholder="Username"
						autocapitalize="off"
						autocomplete="off"
						spellcheck="false"
						class="field w-full pl-11 {error ? 'field-error' : ''}"
						aria-invalid={!!error}
						aria-describedby={error ? 'friend-err' : undefined}
					/>
				</div>
				<button class="btn btn-primary" disabled={!name.trim() || busy}>
					{#if busy}<span class="h-4 w-4 animate-spin rounded-full border-2 border-on-accent/40 border-t-on-accent" aria-hidden="true"></span>{:else}<Icon name="mail" size={18} />{/if}Send request
				</button>
			</form>
			{#if error}<p id="friend-err" class="mt-2 flex items-center gap-1.5 text-body-sm text-bad" role="alert"><Icon name="error" size={16} />{error}</p>{/if}
		</div>
	</div>
</section>
