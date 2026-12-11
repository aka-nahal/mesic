<script lang="ts">
	// Frame for the first-run screens (sign in, quick setup): the signature-gradient wash over the
	// page, the pitch, and a card with progress dots ("STEP 1 OF 2") and Back. Wide screens put the
	// pitch on the left and the card on the right; phones stack them in one centred column.
	import type { Snippet } from 'svelte';
	import Art from './Art.svelte';
	import Icon from '../Icon.svelte';
	import Logo from '../Logo.svelte';

	let {
		step = 0,
		total = 0,
		back,
		pitch = 'Your music, your server.',
		sub = 'Stream your own library in the quality you choose.',
		children
	}: { step?: number; total?: number; back?: () => void; pitch?: string; sub?: string; children: Snippet } = $props();
</script>

<div class="wash pointer-events-none fixed inset-0 z-0" aria-hidden="true"></div>

<!-- Its own scroller, so the frame spans the window whatever column the layout gives pages. -->
<div class="fixed inset-0 z-10 overflow-y-auto overscroll-contain">
<div class="relative mx-auto flex min-h-dvh w-full max-w-[1200px] flex-col px-5 pt-[max(env(safe-area-inset-top),16px)] pb-8 desk:px-14 desk:pt-10">
	<header class="flex justify-center desk:justify-start">
		<Logo size={40} wordmark />
	</header>

	<div class="flex flex-1 flex-col items-center gap-8 pt-8 desk:grid desk:grid-cols-[minmax(0,1fr)_440px] desk:items-center desk:gap-16 desk:pt-0">
		<!-- the pitch -->
		<div class="flex max-w-[400px] flex-col items-center text-center desk:max-w-[560px] desk:items-start desk:text-left">
			<Art class="mb-6 hidden w-40 desk:block" />
			<h1 class="text-headline-lg desk:text-display">{pitch}</h1>
			<p class="mt-3 text-body text-fg-2 desk:mt-5 desk:max-w-[420px] desk:text-title desk:font-medium">{sub}</p>
		</div>

		<!-- the card -->
		<div class="card-in w-full max-w-[400px] desk:max-w-none">
			<div class="rounded-xl border border-line bg-raised/90 p-6 shadow-float backdrop-blur-xl sm:p-8">
				{#if back || total > 1}
					<div class="mb-6 flex h-6 items-center gap-3">
						{#if back}
							<button type="button" onclick={back} aria-label="Back" class="press -my-2 -ml-2 grid h-10 w-10 place-items-center rounded-full text-fg-2 transition-colors hover:bg-fg/6 hover:text-fg"><Icon name="back" size={22} /></button>
						{/if}
						{#if total > 1}
							<ol class="flex items-center gap-1.5" aria-label="Step {step + 1} of {total}">
								{#each Array(total) as _, i (i)}
									<li class="dot h-1.5 rounded-full {i === step ? 'w-6 bg-accent' : i < step ? 'w-1.5 bg-accent' : 'w-1.5 bg-fg/20'}" aria-current={i === step ? 'step' : undefined}></li>
								{/each}
							</ol>
							<span class="ml-auto text-overline text-fg-3 uppercase">Step {step + 1} of {total}</span>
						{/if}
					</div>
				{/if}
				<div class="flex flex-col">{@render children()}</div>
			</div>
		</div>
	</div>
</div>
</div>

<style>
	.wash {
		background: var(--m-bg);
	}
	.wash::before {
		content: '';
		position: absolute;
		inset: 0;
		background: var(--grad-signature);
		opacity: 0.5;
		mask-image: linear-gradient(to bottom, #000 0%, transparent 70%);
	}
	:global([data-theme='light']) .wash::before {
		opacity: 0.3;
	}
	.dot {
		transition:
			width var(--dur-medium) var(--ease-emphasized),
			background-color var(--dur-medium);
	}
	.card-in {
		animation: m-rise var(--dur-slow) var(--ease-emphasized) both;
	}
	@media (prefers-reduced-motion: reduce) {
		.dot {
			transition: none;
		}
		.card-in {
			animation: none;
		}
	}
</style>
