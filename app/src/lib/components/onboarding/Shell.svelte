<script lang="ts">
	// Frame for the first-run screens (sign in, quick setup, guest join): a split card on wide
	// screens (pink artwork panel + form), a single card on phones. Progress dots and Back on top.
	import type { Snippet } from 'svelte';
	import Art from './Art.svelte';
	import Icon from '../Icon.svelte';

	let {
		step = 0,
		total = 0,
		back,
		pitch = 'Your music, streamed from your own server.',
		children
	}: { step?: number; total?: number; back?: () => void; pitch?: string; children: Snippet } = $props();
</script>

<div class="pointer-events-none fixed inset-0 z-0 overflow-hidden" aria-hidden="true">
	<span class="absolute -top-24 -right-40 h-[28rem] w-[28rem] rounded-full border-[18px] border-tint opacity-70"></span>
	<span class="absolute -bottom-32 -left-28 h-80 w-80 rounded-full bg-tint opacity-60"></span>
	<span class="absolute top-1/3 left-[8%] h-24 w-24 rounded-full bg-peach-2"></span>
</div>

<div class="relative z-10 mx-auto flex min-h-[calc(100dvh-env(safe-area-inset-top)-2rem)] w-full max-w-5xl items-center py-4 sm:py-10">
	<div class="grid w-full overflow-hidden rounded-[32px] border border-line bg-white/92 shadow-pink-lg backdrop-blur md:grid-cols-[minmax(0,1fr)_minmax(0,1.1fr)]">
		<aside class="relative hidden flex-col justify-between gap-6 overflow-hidden bg-gradient-to-br from-tint via-mist to-peach-2 p-10 md:flex">
			<div class="flex items-center gap-2.5 text-2xl font-black tracking-[-0.04em] text-primary">
				<svg class="h-9 w-9" viewBox="0 0 64 64" aria-hidden="true"><rect width="64" height="64" rx="16" fill="currentColor" /><rect x="15" y="22" width="8" height="24" rx="4" fill="#fff" /><rect x="28" y="12" width="8" height="40" rx="4" fill="#fff" /><rect x="41" y="25" width="8" height="15" rx="4" class="fill-peach" /></svg>
				Mesic
			</div>
			<Art class="mx-auto w-full max-w-[22rem]" />
			<p class="text-xl leading-snug font-extrabold tracking-tight text-sea">{pitch}</p>
		</aside>
		<div class="flex min-h-[32rem] flex-col p-6 sm:p-10">
			{#if back || total > 1}
			<div class="mb-6 flex h-10 items-center justify-between">
				{#if back}
					<button type="button" onclick={back} aria-label="Back" class="-ml-2 grid h-10 w-10 place-items-center rounded-full text-pink-text transition-colors hover:bg-mist"><Icon name="back" /></button>
				{:else}
					<span class="h-10 w-10"></span>
				{/if}
				{#if total > 1}
					<ol class="flex items-center gap-1.5" aria-label="Step {step + 1} of {total}">
						{#each Array(total) as _, i (i)}
							<li class="dot h-2 rounded-full {i === step ? 'w-6 bg-primary' : i < step ? 'w-2 bg-hot' : 'w-2 bg-tint'}" aria-current={i === step ? 'step' : undefined}></li>
						{/each}
					</ol>
				{/if}
				<span class="h-10 w-10"></span>
			</div>
			{/if}
			<div class="flex flex-1 flex-col">{@render children()}</div>
		</div>
	</div>
</div>

<style>
	.dot {
		transition: width 0.3s var(--ease-out-soft), background-color 0.3s;
	}
	@media (prefers-reduced-motion: reduce) {
		.dot { transition: none; }
	}
</style>
