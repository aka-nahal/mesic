<script lang="ts">
	// Settings → Scrobbling: ListenBrainz token, Last.fm link (and its mesic://lastfm callback).
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';
	import { openUrl } from '@tauri-apps/plugin-opener';
	import { lastfmAuthUrl, lastfmCallback, scrobbleStatus, setListenBrainz, unlinkLastfm } from '$lib/social';
	import { toast, toastError } from '$lib/toast.svelte';
	import type { ScrobbleStatus } from '$lib/types';
	import { isTauri } from '$lib/platform';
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
	// Back from Last.fm: mesic://lastfm?token=... was routed here as ?lastfm_token=.
	$effect(() => {
		const token = page.url.searchParams.get('lastfm_token');
		if (!token) return;
		replaceState('/settings?s=scrobbling', {});
		lastfmCallback(token)
			.then((r) => {
				toast(`Last.fm linked as ${r.name}`);
				return scrobbleStatus().then((s) => (status = s));
			})
			.catch(toastError);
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
	async function connectLastfm() {
		try {
			await openUrl(await lastfmAuthUrl('mesic://lastfm'));
		} catch (e) {
			toastError(e);
		}
	}
	async function disconnectLastfm() {
		try {
			status = await unlinkLastfm();
		} catch (e) {
			toastError(e);
		}
	}
	const badge = (on: boolean) => `rounded-full px-2 py-0.5 text-xs font-bold ${on ? 'bg-ok-soft text-ok' : 'bg-mist text-muted'}`;
</script>

{#if status}
	<Section title="Services">
		<form onsubmit={saveLb} class="space-y-2 px-5 py-4">
			<label for="lb-token" class="flex items-center justify-between gap-3 font-bold">ListenBrainz <span class={badge(status.listenbrainz)}>{status.listenbrainz ? 'Linked' : 'Not linked'}</span></label>
			<p class="text-sm text-muted">Paste your user token from listenbrainz.org/settings.</p>
			<div class="flex gap-2">
				<input id="lb-token" bind:value={lbToken} type="password" autocomplete="off" placeholder={status.listenbrainz ? 'New token (empty to unlink)' : 'User token'} class="min-w-0 flex-1 rounded-full bg-white px-4 py-2 text-sm" />
				<button disabled={busy || (!lbToken.trim() && !status.listenbrainz)} class="pill pill-ghost px-4 text-sm disabled:opacity-40">{lbToken.trim() || !status.listenbrainz ? 'Save' : 'Unlink'}</button>
			</div>
		</form>
		<div class="flex flex-wrap items-center justify-between gap-3 px-5 py-4">
			<div>
				<span class="flex items-center gap-2 font-bold">Last.fm <span class={badge(status.lastfm)}>{status.lastfm ? 'Linked' : status.lastfm_available ? 'Not linked' : 'Not available on this server'}</span></span>
				{#if !status.lastfm && status.lastfm_available && !isTauri}<span class="block text-sm text-muted">Connect Last.fm from the Mesic app.</span>{/if}
			</div>
			{#if status.lastfm}
				<button onclick={disconnectLastfm} class="pill pill-ghost px-4 py-2 text-sm">Disconnect</button>
			{:else if status.lastfm_available && isTauri}
				<button onclick={connectLastfm} class="pill pill-ghost px-4 py-2 text-sm">Connect</button>
			{/if}
		</div>
		{#if status.pending}<p class="px-5 py-3 text-xs text-muted">{status.pending} scrobbles waiting to be sent</p>{/if}
	</Section>
{:else if loaded}
	<p class="rounded-card bg-white p-5 text-sm text-muted shadow-pink">Scrobbling isn't available on this server.</p>
{:else}
	<p class="p-1 text-sm text-muted">Loading…</p>
{/if}
