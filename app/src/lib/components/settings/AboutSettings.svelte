<script lang="ts">
	// Settings → About & account: version, app updates, log out.
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { checkForUpdates, kindFor, openApk, persistUpdatePrefs, updatePrefs, updates } from '$lib/updates.svelte';
	import { toast } from '$lib/toast.svelte';
	import { isTauri } from '$lib/platform';
	import Icon from '../Icon.svelte';
	import Row from './Row.svelte';
	import Section from './Section.svelte';

	let os = $state('');
	$effect(() => {
		api.platform().then((p) => (os = p)).catch(() => {});
	});
	async function checkNow() {
		const found = await checkForUpdates(os);
		if (found) updates.dismissed = false;
		else if (!updates.error) toast('Mesic is up to date');
	}
	async function logout() {
		if (isTauri || playback.playing) await playback.toggle().catch(() => {});
		await api.logout().catch(() => {});
		localStorage.removeItem('mesic.resume'); // downloads and the download key are wiped in Rust
		location.href = '/login';
	}
	const app = $derived(isTauri ? (os === 'android' || os === 'ios' ? 'Mesic for mobile' : 'Mesic for desktop') : 'Mesic web player');
</script>

<Section title="About">
	<div class="flex items-center gap-4 px-5 py-4">
		<svg class="h-12 w-12 shrink-0 text-primary" viewBox="0 0 64 64" aria-hidden="true"><rect width="64" height="64" rx="16" fill="currentColor" /><rect x="15" y="22" width="8" height="24" rx="4" fill="#fff" /><rect x="28" y="12" width="8" height="40" rx="4" fill="#fff" /><rect x="41" y="25" width="8" height="15" rx="4" class="fill-peach" /></svg>
		<div><p class="font-bold">{app}</p><p class="text-sm text-muted">Mesic {updates.current ? `v${updates.current}` : ''}</p></div>
	</div>
	{#if os && kindFor(os) !== 'none'}
		<Row label="Automatically check for updates" for="set-auto-update">
			<input id="set-auto-update" type="checkbox" role="switch" class="switch" bind:checked={updatePrefs.auto} onchange={persistUpdatePrefs} />
		</Row>
		<div class="flex flex-wrap items-center gap-2 px-5 py-4">
			<button onclick={checkNow} disabled={updates.checking} class="pill pill-ghost px-4 py-2 text-sm disabled:opacity-50">{updates.checking ? 'Checking…' : 'Check for updates'}</button>
			{#if updates.available}
				<span class="text-sm font-semibold text-pink-text">v{updates.available.version} available</span>
				{#if updates.available.kind === 'android'}<button onclick={() => openApk()} class="pill pill-primary px-4 py-2 text-sm">Update available – download APK</button>{/if}
			{/if}
			{#if updates.error}<p class="w-full text-sm text-bad">Update check failed: {updates.error}</p>{/if}
		</div>
	{/if}
</Section>

<Section title="Account">
	<button onclick={logout} class="flex w-full items-center gap-3 rounded-card px-5 py-4 text-left font-bold text-bad transition-colors hover:bg-bad-soft">
		<span class="grid h-10 w-10 shrink-0 place-items-center rounded-2xl bg-bad-soft"><Icon name="logout" size={22} /></span>Log out
	</button>
</Section>
