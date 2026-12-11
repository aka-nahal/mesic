<script lang="ts">
	// Settings → Scrobbling: ListenBrainz token; Last.fm status (linking it needs the Mesic app).
	import { scrobbleStatus, setListenBrainz, unlinkLastfm } from '$lib/social';
	import { toast, toastError } from '$lib/toast.svelte';
	import type { ScrobbleStatus } from '$lib/types';
	import EmptyState from '../EmptyState.svelte';
	import Row from './Row.svelte';
	import Section from './Section.svelte';

	let status = $state<ScrobbleStatus | null>(null);
	let loaded = $state(false);
	let lbToken = $state('');
	let busy = $state(false);

	$effect(() => {
		scrobbleStatus()
			.then((s) => (status = s))
			.catch(() => {})
			.finally(() => (loaded = true));
	});

	async function saveLb(e: SubmitEvent) {
		e.preventDefault();
		busy = true;
		try {
			status = await setListenBrainz(lbToken.trim());
			toast(lbToken.trim() ? 'ListenBrainz linked' : 'ListenBrainz unlinked');
			lbToken = '';
		} catch (err) {
			toastError(err);
		} finally {
			busy = false;
		}
	}
	async function disconnectLastfm() {
		try {
			status = await unlinkLastfm();
		} catch (e) {
			toastError(e);
		}
	}
</script>

{#snippet badge(on: boolean, text: string)}
	<span class="tag {on ? 'text-ok' : 'text-fg-3'}">{text}</span>
{/snippet}

{#if status}
	<Section title="ListenBrainz">
		<form onsubmit={saveLb} class="px-5 py-4">
			<div class="flex items-center gap-3">
				<label for="lb-token" class="flex-1 text-body-strong">User token</label>
				{@render badge(status.listenbrainz, status.listenbrainz ? 'Linked' : 'Not linked')}
			</div>
			<p class="mt-0.5 text-body-sm text-fg-2">Paste your token from listenbrainz.org/settings.</p>
			<div class="mt-3 flex gap-2">
				<input id="lb-token" bind:value={lbToken} type="password" autocomplete="off" placeholder={status.listenbrainz ? 'New token (empty to unlink)' : 'User token'} class="field min-w-0 flex-1" />
				<button disabled={busy || (!lbToken.trim() && !status.listenbrainz)} class="btn {lbToken.trim() || !status.listenbrainz ? 'btn-primary' : 'btn-secondary'}">{lbToken.trim() || !status.listenbrainz ? 'Save' : 'Unlink'}</button>
			</div>
		</form>
	</Section>
	<Section title="Last.fm" footer={status.pending ? `${status.pending} scrobbles waiting to be sent` : undefined}>
		<Row label="Last.fm" hint={status.lastfm ? 'Your plays go to Last.fm' : status.lastfm_available ? 'Connect Last.fm from the Mesic app.' : 'Not available on this server'}>
			{#if status.lastfm}
				<button type="button" onclick={disconnectLastfm} class="btn btn-secondary">Disconnect</button>
			{:else}
				{@render badge(false, status.lastfm_available ? 'Not linked' : 'Unavailable')}
			{/if}
		</Row>
	</Section>
{:else if loaded}
	<div class="card desk:bg-raised"><EmptyState icon="radio" title="Scrobbling isn't available" body="This server doesn't send plays to ListenBrainz or Last.fm." /></div>
{:else}
	<div class="list-card desk:bg-raised">
		<div class="px-5 py-4"><div class="skeleton h-4 w-32 rounded-xs"></div><div class="skeleton mt-2 h-3 w-56 rounded-xs"></div></div>
		<div class="px-5 py-4"><div class="skeleton h-4 w-24 rounded-xs"></div><div class="skeleton mt-2 h-3 w-48 rounded-xs"></div></div>
	</div>
{/if}
