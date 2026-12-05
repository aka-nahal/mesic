<script lang="ts">
	// One-time quick setup after the first sign-in on this device (settings.onboarded), then Done.
	import { tick } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { downloads } from '$lib/downloads.svelte';
	import { isMobile, isTauri } from '$lib/platform';
	import { persistSettings, settings } from '$lib/settings.svelte';
	import { privacy, setPrivacy } from '$lib/social';
	import { toastError } from '$lib/toast.svelte';
	import Shell from '$lib/components/onboarding/Shell.svelte';
	import Segmented from '$lib/components/Segmented.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import { safeNext, stepGuard } from '$lib/nav';

	const nextParam = page.url.searchParams.get('next');
	const next = safeNext(nextParam);
	// Quick setup is shown once: a later visit goes straight on.
	const already = settings.onboarded;
	$effect(() => {
		if (already) void goto(next, { replaceState: true });
	});
	let stepAt = 0;
	const guard = (e: MouseEvent) => stepGuard(stepAt, e);
	const offset = isTauri ? 3 : 1; // welcome, server, sign in came first in the app
	const total = offset + 2;

	let step = $state<'setup' | 'done'>('setup');
	let name = $state('');
	let share = $state<boolean | null>(null);
	$effect(() => {
		api.session().then((s) => (name = s?.user.username ?? '')).catch(() => {});
		privacy().then((p) => (share = p.share_activity)).catch(() => {});
	});

	const tiers = (['low', 'normal', 'high', 'original'] as const).map((v) => ({ v, label: v }));
	const dl = $derived(isTauri && isMobile ? downloads.status?.settings : undefined);

	async function toggleShare(on: boolean) {
		share = on;
		try {
			share = (await setPrivacy({ share_activity: on })).share_activity;
		} catch (e) {
			share = !on;
			toastError(e);
		}
	}
	function markDone() {
		settings.onboarded = true;
		persistSettings();
	}
	async function finishSetup(e: SubmitEvent) {
		e.preventDefault();
		markDone();
		step = 'done';
		stepAt = performance.now();
		await tick();
		document.querySelector<HTMLElement>('[data-autofocus]')?.focus();
	}
	function start(e?: SubmitEvent) {
		e?.preventDefault();
		markDone();
		void goto(next, { replaceState: true });
	}
	const shortcuts = [
		['Space', 'Play or pause'],
		['← →', 'Seek 5 seconds (Shift: previous / next song)'],
		[navigator.platform.startsWith('Mac') ? '⌘ K' : 'Ctrl K', 'Search'],
		[navigator.platform.startsWith('Mac') ? '⌘ ,' : 'Ctrl ,', 'Settings']
	] as const;
</script>

<svelte:head><title>Mesic · Quick setup</title></svelte:head>

{#if !already}
<Shell step={offset + (step === 'done' ? 1 : 0)} {total} back={step === 'done' ? () => (step = 'setup') : undefined} pitch={step === 'done' ? 'Enjoy the music.' : 'A few choices now; change them any time in Settings.'}>
	{#if step === 'setup'}
		<form onsubmit={finishSetup} class="flex flex-1 flex-col">
			<p class="eyebrow">Quick setup</p>
			<h1 class="h-display mt-2 text-4xl sm:text-5xl">Make it yours</h1>
			<p class="mt-3 text-muted">Pick how Mesic sounds and what it shares. Everything here is in Settings too.</p>

			<div class="mt-6 space-y-5">
				<div>
					<p class="mb-2 text-sm font-bold">Streaming quality on Wi-Fi</p>
					<Segmented name="wifiTier" label="Streaming quality on Wi-Fi" options={tiers} value={settings.wifiTier} onchange={(v) => ((settings.wifiTier = v), persistSettings())} />
				</div>
				<div>
					<p class="mb-2 text-sm font-bold">Streaming quality on mobile data</p>
					<Segmented name="mobileTier" label="Streaming quality on mobile data" options={tiers} value={settings.mobileTier} onchange={(v) => ((settings.mobileTier = v), persistSettings())} />
				</div>
				{#if dl}
					<label class="flex items-center justify-between gap-4 rounded-2xl bg-frost px-4 py-3">
						<span><span class="block font-bold">Download on Wi-Fi only</span><span class="block text-sm text-muted">Saves your mobile data</span></span>
						<input type="checkbox" role="switch" class="switch" checked={dl.wifi_only} onchange={(e) => downloads.setSettings({ wifi_only: e.currentTarget.checked })} />
					</label>
				{/if}
				<label class="flex items-center justify-between gap-4 rounded-2xl bg-frost px-4 py-3">
					<span><span class="block font-bold">Share what I'm playing with friends</span><span class="block text-sm text-muted">People on this server who share too see it in Friends</span></span>
					<input type="checkbox" role="switch" class="switch" checked={!!share} disabled={share === null} onchange={(e) => toggleShare(e.currentTarget.checked)} />
				</label>
			</div>

			<div class="mt-auto flex flex-col gap-2 pt-8 sm:flex-row">
				<button onclick={guard} class="pill pill-primary flex-1 py-3.5 text-lg shadow-pink">Continue</button>
				<button type="button" onclick={() => start()} class="pill pill-ghost px-6 py-3.5">Skip</button>
			</div>
		</form>
	{:else}
		<form onsubmit={start} class="flex flex-1 flex-col">
			<div class="grid h-20 w-20 place-items-center rounded-full bg-gradient-to-br from-hot to-primary text-white shadow-pink-lg"><Icon name="check" size={44} /></div>
			<h1 class="h-display mt-6 text-5xl">You're all set{name ? `, ${name}` : ''}!</h1>
			<p class="mt-3 text-lg text-muted">Your library is ready. Like songs to build your mixes, and start a group session to listen with friends.</p>
			{#if !isMobile}
				<div class="mt-6 rounded-2xl bg-frost p-4">
					<p class="mb-2 flex items-center gap-2 text-sm font-bold"><Icon name="keyboard" size={18} class="text-pink-text" />Keyboard shortcuts</p>
					<dl class="grid grid-cols-[auto_1fr] gap-x-3 gap-y-1.5 text-sm">
						{#each shortcuts as [k, v] (k)}
							<dt><kbd class="rounded-lg border border-line bg-white px-2 py-0.5 font-mono text-xs font-bold text-sea">{k}</kbd></dt>
							<dd class="text-muted">{v}</dd>
						{/each}
					</dl>
				</div>
			{/if}
			<div class="mt-auto pt-8">
				<button data-autofocus onclick={guard} class="pill pill-primary w-full py-3.5 text-lg shadow-pink">Start listening</button>
			</div>
		</form>
	{/if}
</Shell>
{/if}
