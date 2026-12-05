<script lang="ts">
	import { goto } from '$app/navigation';
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import AudioSettings from '$lib/components/AudioSettings.svelte';
	import SocialSettings from '$lib/components/SocialSettings.svelte';
	import { persistSettings, settings } from '$lib/settings.svelte';
	import { downloads } from '$lib/downloads.svelte';
	import { fmtBytes, pickEvictions } from '$lib/dl';
	import { checkForUpdates, kindFor, openApk, persistUpdatePrefs, updatePrefs, updates } from '$lib/updates.svelte';
	import { toast } from '$lib/toast.svelte';
	import { isTauri } from '$lib/platform';

	const tiers = ['low', 'normal', 'high', 'original'] as const;
	const qualities = [
		{ key: 'wifiTier', label: 'Wi-Fi streaming' },
		{ key: 'mobileTier', label: 'Mobile data streaming' }
	] as const;
	const limits = [0, 1024, 2048, 5120, 10240, 20480, 51200];
	const dlTiers = ['low', 'normal', 'high'] as const;
	const dl = $derived(downloads.status?.settings);
	let pendingLimit = $state<number | null>(null);
	const evictPreview = $derived(pendingLimit ? pickEvictions(downloads.items, pendingLimit * 1024 * 1024) : []);
	const sleepOptions = [15, 30, 45, 60];

	async function logout() {
		if (isTauri || playback.playing) await playback.toggle().catch(() => {});
		await api.logout().catch(() => {});
		localStorage.removeItem('mesic.resume'); // downloads and the download key are wiped in Rust
		location.href = '/login';
	}
	$effect(() => persistSettings());

	let os = $state('');
	$effect(() => {
		api.platform().then((p) => (os = p)).catch(() => {});
	});
	async function checkNow() {
		const found = await checkForUpdates(os);
		if (found) updates.dismissed = false;
		else if (!updates.error) toast('Mesic is up to date');
	}
</script>

<h1 class="h-display mt-6 mb-5 text-4xl lg:text-5xl">Settings</h1>

<section class="mb-5 space-y-3 rounded-card bg-white p-5 shadow-pink">
	<h2 class="text-xl font-extrabold tracking-tight">Quality</h2>
	{#each qualities as q (q.key)}
		<label class="flex items-center justify-between">{q.label}
			<select bind:value={settings[q.key]} class="rounded-xl bg-white px-2 py-1">
				{#each tiers as t (t)}<option value={t}>{t}</option>{/each}
			</select>
		</label>
	{/each}
</section>

{#if dl}
	<section class="mb-5 space-y-3 rounded-card bg-white p-5 shadow-pink">
		<h2 class="flex items-center justify-between text-xl font-extrabold tracking-tight">Downloads <a href="/downloads" class="text-sm font-semibold text-pink-text hover:text-sea">Manage ({fmtBytes(downloads.status?.used_bytes ?? 0)})</a></h2>
		<label class="flex items-center justify-between">Download quality
			<select value={dl.tier} onchange={(e) => downloads.setSettings({ tier: e.currentTarget.value as (typeof dlTiers)[number] })} class="rounded-xl bg-white px-2 py-1">
				{#each dlTiers as t (t)}<option value={t}>{t}</option>{/each}
			</select>
		</label>
		<label class="flex items-center justify-between">Download on Wi-Fi only
			<input type="checkbox" checked={dl.wifi_only} onchange={(e) => downloads.setSettings({ wifi_only: e.currentTarget.checked })} class="h-5 w-5 accent-primary" />
		</label>
		<label class="flex items-center justify-between">Auto-download Liked Songs
			<input type="checkbox" checked={dl.auto_liked} onchange={(e) => downloads.setSettings({ auto_liked: e.currentTarget.checked })} class="h-5 w-5 accent-primary" />
		</label>
		<label class="flex items-center justify-between">Storage limit
			<select value={dl.limit_mb} onchange={(e) => (pendingLimit = Number(e.currentTarget.value))} class="rounded-xl bg-white px-2 py-1">
				{#each limits as l (l)}<option value={l}>{l ? fmtBytes(l * 1024 * 1024) : 'No limit'}</option>{/each}
			</select>
		</label>
		{#if pendingLimit !== null}
			<div class="rounded-2xl bg-mist p-3 text-sm">
				<p>{evictPreview.length ? `This removes the ${evictPreview.length} oldest download${evictPreview.length === 1 ? '' : 's'} (${fmtBytes(evictPreview.reduce((s, i) => s + i.bytes, 0))}).` : 'Nothing needs to be removed.'} When full, the oldest downloads make room for new ones.</p>
				<div class="mt-2 flex gap-2">
					<button onclick={() => { downloads.setSettings({ limit_mb: pendingLimit ?? 0 }); pendingLimit = null; }} class="rounded-full bg-primary px-3 py-1 font-semibold text-white transition-colors hover:bg-sea">Apply</button>
					<button onclick={() => (pendingLimit = null)} class="rounded-full bg-mist px-3 py-1 font-semibold text-pink-text transition-colors hover:bg-tint">Cancel</button>
				</div>
			</div>
		{/if}
		<p class="text-xs text-muted">Downloads are encrypted and only play in Mesic. They keep working offline as long as the app connects to the server every {downloads.status?.checkin_days ?? 30} days.</p>
	</section>
{/if}

<section class="mb-5 space-y-3 rounded-card bg-white p-5 shadow-pink">
	<h2 class="text-xl font-extrabold tracking-tight">Playback</h2>
	<AudioSettings />
	<label class="flex items-center justify-between gap-4">Volume
		<input type="range" min="0" max="1" step="0.01" value={settings.volume} oninput={(e) => playback.setVolume(Number(e.currentTarget.value))} class="w-40" />
	</label>
</section>

<SocialSettings />

<section class="mb-5 space-y-2 rounded-card bg-white p-5 shadow-pink">
	<h2 class="text-xl font-extrabold tracking-tight">Sleep timer</h2>
	{#if !playback.sleepAvailable}
		<p class="text-sm text-muted">Music is playing on another device; set the sleep timer there.</p>
	{/if}
	<div class="flex flex-wrap gap-2">
		{#each sleepOptions as m (m)}
			<button onclick={() => playback.setSleep(m)} disabled={!playback.sleepAvailable} class="rounded-full bg-mist px-3 py-1 text-sm disabled:opacity-50 font-semibold text-pink-text transition-colors hover:bg-tint">{m} min</button>
		{/each}
		<button onclick={() => playback.setSleep('track')} disabled={!playback.sleepAvailable} aria-pressed={playback.sleep === 'track'} class="rounded-full px-3 py-1 text-sm font-semibold transition-colors {playback.sleep === 'track' ? 'bg-primary text-white' : 'bg-mist text-pink-text hover:bg-tint'} disabled:opacity-50">End of track</button>
		{#if playback.sleep !== null}<button onclick={() => playback.setSleep(null)} class="rounded-full bg-mist px-3 py-1 text-sm font-semibold text-pink-text transition-colors hover:bg-tint">Off</button>{/if}
	</div>
	{#if typeof playback.sleep === 'number'}
		<p class="text-sm text-muted">Stops at {new Date(playback.sleep).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}</p>
	{/if}
</section>

<section class="mb-5 space-y-3 rounded-card bg-white p-5 shadow-pink">
	<h2 class="text-xl font-extrabold tracking-tight">About</h2>
	<p class="text-sm text-muted">Mesic {updates.current ? `v${updates.current}` : ''}</p>
	{#if os && kindFor(os) !== 'none'}
		<label class="flex items-center justify-between">Automatically check for updates
			<input type="checkbox" bind:checked={updatePrefs.auto} onchange={persistUpdatePrefs} class="h-5 w-5 accent-primary" />
		</label>
		<div class="flex flex-wrap items-center gap-2">
			<button onclick={checkNow} disabled={updates.checking} class="rounded-full bg-mist px-3 py-1 text-sm disabled:opacity-50 font-semibold text-pink-text transition-colors hover:bg-tint">{updates.checking ? 'Checking…' : 'Check for updates'}</button>
			{#if updates.available}
				<span class="text-sm text-pink-text">v{updates.available.version} available</span>
				{#if updates.available.kind === 'android'}<button onclick={() => openApk()} class="rounded-full bg-primary px-3 py-1 text-sm font-semibold text-white transition-colors hover:bg-sea">Update available – download APK</button>{/if}
			{/if}
		</div>
		{#if updates.error}<p class="text-sm text-bad">Update check failed: {updates.error}</p>{/if}
	{/if}
</section>

<button onclick={logout} class="rounded-full bg-bad-soft px-5 py-2.5 font-bold text-bad transition-colors hover:bg-bad hover:text-white">Log out</button>
