<script lang="ts">
	import { goto } from '$app/navigation';
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { persistSettings, settings } from '$lib/settings.svelte';

	const tiers = ['low', 'normal', 'high', 'original'] as const;
	const qualities = [
		{ key: 'wifiTier', label: 'Wi-Fi streaming' },
		{ key: 'mobileTier', label: 'Mobile data streaming' },
		{ key: 'downloadTier', label: 'Downloads' }
	] as const;
	const sleepOptions = [15, 30, 45, 60];

	async function logout() {
		await playback.toggle().catch(() => {});
		await api.logout();
		localStorage.removeItem('mesic.resume');
		location.href = '/login';
	}
	$effect(() => persistSettings());
</script>

<h1 class="my-4 text-2xl font-bold">Settings</h1>

<section class="mb-6 space-y-3">
	<h2 class="font-semibold">Quality</h2>
	{#each qualities as q (q.key)}
		<label class="flex items-center justify-between">{q.label}
			<select bind:value={settings[q.key]} class="rounded bg-neutral-900 px-2 py-1">
				{#each tiers as t (t)}<option value={t}>{t}</option>{/each}
			</select>
		</label>
	{/each}
</section>

<section class="mb-6 space-y-3">
	<h2 class="font-semibold">Playback</h2>
	<label class="flex items-center justify-between gap-4">Crossfade: {settings.crossfadeS} s
		<input type="range" min="0" max="12" step="1" bind:value={settings.crossfadeS} class="w-40" />
	</label>
	<label class="flex items-center justify-between gap-4">Volume
		<input type="range" min="0" max="1" step="0.01" value={settings.volume} oninput={(e) => playback.setVolume(Number(e.currentTarget.value))} class="w-40" />
	</label>
</section>

<section class="mb-6 space-y-2">
	<h2 class="font-semibold">Sleep timer</h2>
	<div class="flex flex-wrap gap-2">
		{#each sleepOptions as m (m)}
			<button onclick={() => playback.setSleep(m)} class="rounded-full bg-neutral-800 px-3 py-1 text-sm">{m} min</button>
		{/each}
		<button onclick={() => playback.setSleep('track')} aria-pressed={playback.sleep === 'track'} class="rounded-full px-3 py-1 text-sm {playback.sleep === 'track' ? 'bg-lime-400 text-black' : 'bg-neutral-800'}">End of track</button>
		{#if playback.sleep !== null}<button onclick={() => playback.setSleep(null)} class="rounded-full bg-neutral-800 px-3 py-1 text-sm">Off</button>{/if}
	</div>
	{#if typeof playback.sleep === 'number'}
		<p class="text-sm text-neutral-400">Stops at {new Date(playback.sleep).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}</p>
	{/if}
</section>

<button onclick={logout} class="rounded-full bg-neutral-800 px-4 py-2 text-red-400">Log out</button>
