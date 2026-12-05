<script lang="ts">
	// Settings for autoplay, group sync latency, scrobbling, privacy (settings page).
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';
	import { openUrl } from '@tauri-apps/plugin-opener';
	import { persistSettings, settings } from '$lib/settings.svelte';
	import { lastfmAuthUrl, lastfmCallback, privacy, scrobbleStatus, setListenBrainz, setPrivacy, unlinkLastfm } from '$lib/social';
	import { LATENCY_MAX, LATENCY_MIN } from '$lib/tap';
	import { toast, toastError } from '$lib/toast.svelte';
	import type { ScrobbleStatus } from '$lib/types';
	import { isTauri } from '$lib/platform';

	let status = $state<ScrobbleStatus | null>(null);
	let shareActivity = $state<boolean | null>(null);
	let lbToken = $state('');
	let busy = $state(false);

	$effect(() => {
		scrobbleStatus().then((s) => (status = s)).catch(() => {});
		privacy().then((p) => (shareActivity = p.share_activity)).catch(() => {});
	});
	// Back from Last.fm: mesic://lastfm?token=... was routed here as ?lastfm_token=.
	$effect(() => {
		const token = page.url.searchParams.get('lastfm_token');
		if (!token) return;
		replaceState('/settings', {});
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
	async function toggleShare(on: boolean) {
		shareActivity = on;
		try {
			shareActivity = (await setPrivacy({ share_activity: on })).share_activity;
		} catch (e) {
			shareActivity = !on;
			toastError(e);
		}
	}
	function setLatency(v: number) {
		settings.latencyMs = v;
		persistSettings();
	}
</script>

<section class="mb-5 space-y-3 rounded-card bg-white p-5 shadow-pink">
	<h2 class="text-xl font-extrabold tracking-tight">Discovery</h2>
	<label class="flex items-center justify-between gap-4">
		<span>Autoplay<span class="block text-xs text-muted">Keep playing similar songs when the queue ends</span></span>
		<input type="checkbox" checked={settings.autoplay} onchange={(e) => { settings.autoplay = e.currentTarget.checked; settings.autoplaySet = true; persistSettings(); }} class="h-5 w-5 accent-primary" />
	</label>
</section>

{#if isTauri}<section class="mb-5 space-y-3 rounded-card bg-white p-5 shadow-pink">
	<h2 class="text-xl font-extrabold tracking-tight">Group play</h2>
	<label class="flex items-center justify-between gap-4">
		<span>Latency offset: {settings.latencyMs} ms<span class="block text-xs text-muted">Plays this much earlier to stay in sync in Listen together</span></span>
		<input type="range" min={LATENCY_MIN} max={LATENCY_MAX} step="5" value={settings.latencyMs} onchange={(e) => setLatency(Number(e.currentTarget.value))} class="w-40" />
	</label>
	<a href="/settings/calibrate" class="inline-block rounded-full bg-mist px-4 py-2 text-sm font-semibold text-pink-text transition-colors hover:bg-tint">Calibrate: tap on the beat</a>
</section>{/if}

<section class="mb-5 space-y-3 rounded-card bg-white p-5 shadow-pink">
	<h2 class="text-xl font-extrabold tracking-tight">Listening</h2>
	<div class="flex gap-2">
		<a href="/history" class="rounded-full bg-mist px-4 py-2 text-sm font-semibold text-pink-text transition-colors hover:bg-tint">History</a>
		<a href="/wrapped" class="rounded-full bg-mist px-4 py-2 text-sm font-semibold text-pink-text transition-colors hover:bg-tint">Wrapped</a>
	</div>
	{#if shareActivity !== null}
		<label class="flex items-center justify-between gap-4">
			<span>Share what I'm playing<span class="block text-xs text-muted">Friends on this server see it in Friend activity</span></span>
			<input type="checkbox" checked={shareActivity} onchange={(e) => toggleShare(e.currentTarget.checked)} class="h-5 w-5 accent-primary" />
		</label>
	{/if}
</section>

{#if status}
	<section class="mb-5 space-y-3 rounded-card bg-white p-5 shadow-pink">
		<h2 class="text-xl font-extrabold tracking-tight">Scrobbling</h2>
		<form onsubmit={saveLb} class="space-y-1">
			<label for="lb-token" class="flex items-center justify-between text-sm">ListenBrainz <span class="text-xs {status.listenbrainz ? 'text-pink-text' : 'text-muted'}">{status.listenbrainz ? 'Linked' : 'Not linked'}</span></label>
			<div class="flex gap-2">
				<input id="lb-token" bind:value={lbToken} type="password" autocomplete="off" placeholder={status.listenbrainz ? 'New token (empty to unlink)' : 'User token'} class="min-w-0 flex-1 rounded-xl bg-white px-3 py-2 text-sm" />
				<button disabled={busy || (!lbToken.trim() && !status.listenbrainz)} class="rounded-full bg-mist px-4 text-sm disabled:opacity-40 font-semibold text-pink-text transition-colors hover:bg-tint">{lbToken.trim() || !status.listenbrainz ? 'Save' : 'Unlink'}</button>
			</div>
		</form>
		<div class="flex items-center justify-between text-sm">
			<span>Last.fm <span class="text-xs {status.lastfm ? 'text-pink-text' : 'text-muted'}">{status.lastfm ? 'Linked' : status.lastfm_available ? 'Not linked' : 'Not available on this server'}</span></span>
			{#if status.lastfm}
				<button onclick={disconnectLastfm} class="rounded-full bg-mist px-4 py-2 font-semibold text-pink-text transition-colors hover:bg-tint">Disconnect</button>
			{:else if status.lastfm_available && isTauri}
				<button onclick={connectLastfm} class="rounded-full bg-mist px-4 py-2 font-semibold text-pink-text transition-colors hover:bg-tint">Connect</button>
			{/if}
		</div>
		{#if status.pending}<p class="text-xs text-muted">{status.pending} scrobbles waiting to be sent</p>{/if}
	</section>
{/if}
