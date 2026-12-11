<script lang="ts">
	// One-time quick setup after the first sign-in on this device (settings.onboarded), then Done.
	import { tick } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { isMobile } from '$lib/platform';
	import { persistSettings, settings } from '$lib/settings.svelte';
	import { session } from '$lib/session.svelte';
	import { privacy, setPrivacy } from '$lib/social';
	import { toastError } from '$lib/toast.svelte';
	import Shell from '$lib/components/onboarding/Shell.svelte';
	import Shortcuts from '$lib/components/settings/Shortcuts.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import { safeNext, stepGuard } from '$lib/nav';
	import { CHOICES, choiceBitrateLabel, choiceLabel, type TierChoice } from '$lib/quality';
	import { quality, setChoice } from '$lib/quality.svelte';

	const nextParam = page.url.searchParams.get('next');
	const next = safeNext(nextParam);
	// Quick setup is shown once: a later visit goes straight on.
	const already = settings.onboarded;
	$effect(() => {
		if (already) void goto(next, { replaceState: true });
	});
	let stepAt = 0;
	const guard = (e: MouseEvent) => stepGuard(stepAt, e);

	let step = $state<'setup' | 'done'>('setup');
	let name = $state('');
	let share = $state<boolean | null>(null);
	$effect(() => {
		api.session().then((s) => (name = s?.user.username ?? '')).catch(() => {});
		privacy().then((p) => (share = p.share_activity)).catch(() => {});
	});

	const ROW_TEXT: Record<TierChoice, string> = {
		auto: 'High on Wi-Fi, steps down if the stream stalls',
		low: 'Saves data; fine for speech and noisy places',
		normal: 'Good everyday quality',
		high: 'Near-transparent for good headphones',
		original: 'The untouched source files, lossless when they are'
	};
	const originalOk = $derived(session.allowOriginal || quality.originalAllowed);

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
</script>

<svelte:head><title>Mesic · Quick setup</title></svelte:head>

{#if !already}
	<Shell
		step={1}
		total={2}
		back={step === 'done' ? () => (step = 'setup') : undefined}
		pitch={step === 'done' ? 'Enjoy the music.' : 'A few choices now. Change them any time.'}
		sub={step === 'done' ? (isMobile ? 'Like songs to build your mixes.' : 'Like songs to build your mixes; press F for full screen.') : 'Lossless at home, data-friendly on the go: Mesic picks the stream for the network you are on.'}
	>
		{#if step === 'setup'}
			<form onsubmit={finishSetup} class="flex flex-col">
				<h2 class="text-[20px] leading-tight font-extrabold tracking-[-0.3px]">Quick setup</h2>
				<p class="mt-1.5 text-body-sm text-fg-2">Everything here is in Settings too.</p>

				<fieldset class="mt-6">
					<legend class="mb-2 flex items-center gap-2 text-label text-fg-2"><Icon name="wifi" size={18} />Sound quality on Wi-Fi</legend>
					<div class="flex flex-col gap-1.5">
						{#each CHOICES as c (c)}
							{@const ok = c !== 'original' || originalOk}
							{@const on = settings.quality.wifi === c}
							<label class="choice flex items-center gap-3 rounded-md border px-3.5 py-2.5 transition-colors {on ? 'border-accent/60 bg-accent/12' : 'border-line hover:bg-fg/4'} {ok ? 'cursor-pointer' : 'cursor-default opacity-50'}">
								<input type="radio" name="wifi" value={c} class="sr-only" checked={on} disabled={!ok} onchange={() => setChoice('wifi', c)} />
								<span class="grid h-5 w-5 shrink-0 place-items-center rounded-full border-2 {on ? 'border-accent' : 'border-fg-3'}" aria-hidden="true">
									{#if on}<span class="h-2.5 w-2.5 rounded-full bg-accent"></span>{/if}
								</span>
								<span class="min-w-0 flex-1">
									<span class="flex items-baseline gap-2"><span class="text-body-strong">{choiceLabel(c)}</span><span class="text-caption text-fg-3">{choiceBitrateLabel(c)}</span></span>
									<span class="mt-0.5 block truncate text-caption text-fg-2">{ok ? ROW_TEXT[c] : 'Turned off on this server'}</span>
								</span>
							</label>
						{/each}
					</div>
				</fieldset>

				<div class="mt-5 list-card">
					<label class="flex cursor-pointer items-center gap-4 px-4 py-3.5">
						<span class="min-w-0 flex-1"><span class="block text-body-strong">Share what I'm playing</span><span class="mt-0.5 block text-caption text-fg-2">Friends on this server see it in Friends</span></span>
						<input type="checkbox" role="switch" class="switch" checked={!!share} disabled={share === null} onchange={(e) => toggleShare(e.currentTarget.checked)} />
					</label>
					<label class="flex cursor-pointer items-center gap-4 px-4 py-3.5">
						<span class="min-w-0 flex-1"><span class="block text-body-strong">Autoplay</span><span class="mt-0.5 block text-caption text-fg-2">Keep playing similar songs when the queue ends</span></span>
						<input type="checkbox" role="switch" class="switch" checked={settings.autoplay} onchange={(e) => { settings.autoplay = e.currentTarget.checked; settings.autoplaySet = true; persistSettings(); }} />
					</label>
				</div>

				<div class="mt-6 flex flex-col gap-2">
					<button type="submit" onclick={guard} class="btn btn-primary h-12 w-full text-[16px]">Continue</button>
					<button type="button" onclick={() => start()} class="btn btn-ghost h-11 w-full">Skip for now</button>
				</div>
			</form>
		{:else}
			<form onsubmit={start} class="flex flex-col items-center text-center">
				<span class="done grid h-24 w-24 place-items-center rounded-full text-white" aria-hidden="true"><Icon name="check" size={52} /></span>
				<h2 class="mt-6 text-headline">You're all set{name ? `, ${name}` : ''}!</h2>
				<p class="mt-2 text-body text-fg-2">Your library is ready. Like songs to build your mixes.</p>
				{#if !isMobile}
					<div class="mt-6 w-full rounded-md bg-fg/4 p-4 text-left">
						<p class="mb-3 flex items-center gap-2 text-label text-fg-2"><Icon name="keyboard" size={18} />Keyboard shortcuts</p>
						<Shortcuts short />
					</div>
				{/if}
				<button type="submit" data-autofocus onclick={guard} class="btn btn-primary mt-6 h-12 w-full text-[16px]">Start listening</button>
			</form>
		{/if}
	</Shell>
{/if}

<style>
	.choice:has(input:focus-visible) {
		outline: 2px solid var(--m-accent);
		outline-offset: 2px;
	}
	.done {
		background: var(--grad-signature);
		box-shadow: 0 18px 40px -12px rgb(212 42 108 / 0.65);
		animation: m-pop var(--dur-slow) var(--ease-emphasized) both;
	}
	@media (prefers-reduced-motion: reduce) {
		.done {
			animation: none;
		}
	}
</style>
