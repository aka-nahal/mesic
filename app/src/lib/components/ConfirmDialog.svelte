<script lang="ts">
	// The in-app confirm (see confirm.svelte.ts): alertdialog, focus moves in and comes back,
	// Tab stays inside, Escape and a tap outside cancel.
	import { tick } from 'svelte';
	import { answer, confirmState } from '$lib/confirm.svelte';

	let box = $state<HTMLElement>();
	let cancelBtn = $state<HTMLButtonElement>();
	let returnTo: HTMLElement | null = null;
	const o = $derived(confirmState.opts);

	$effect(() => {
		if (!confirmState.open) return;
		returnTo = document.activeElement instanceof HTMLElement ? document.activeElement : null;
		// Destructive confirms start on Cancel, so Enter alone never ends anything.
		void tick().then(() => (o.danger ? cancelBtn : box?.querySelector<HTMLButtonElement>('[data-confirm]'))?.focus());
		return () => {
			const el = returnTo;
			returnTo = null;
			requestAnimationFrame(() => el?.isConnected && el.focus({ preventScroll: true }));
		};
	});

	function onkeydown(e: KeyboardEvent) {
		if (!confirmState.open) return;
		if (e.key === 'Escape') {
			e.preventDefault();
			e.stopPropagation();
			answer(false);
		} else if (e.key === 'Tab' && box) {
			const f = [...box.querySelectorAll<HTMLElement>('button')];
			const i = f.indexOf(document.activeElement as HTMLElement);
			e.preventDefault();
			f[(i + (e.shiftKey ? -1 : 1) + f.length) % f.length]?.focus();
		}
	}
</script>

<svelte:window {onkeydown} />

{#if confirmState.open}
	<div class="fade fixed inset-0 z-50 grid place-items-end bg-ink/40 p-3 backdrop-blur-sm sm:place-items-center" role="presentation" onclick={(e) => e.target === e.currentTarget && answer(false)}>
		<div
			bind:this={box}
			role="alertdialog"
			aria-modal="true"
			aria-labelledby="confirm-title"
			aria-describedby={o.message ? 'confirm-text' : undefined}
			class="pop w-full max-w-sm rounded-[28px] border border-line bg-white p-6 pb-[max(1.5rem,env(safe-area-inset-bottom))] shadow-pink-lg sm:pb-6"
		>
			<h2 id="confirm-title" class="text-2xl font-black tracking-[-0.03em] text-ink">{o.title}</h2>
			{#if o.message}<p id="confirm-text" class="mt-2 text-sm text-muted">{o.message}</p>{/if}
			<div class="mt-6 flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
				<button bind:this={cancelBtn} onclick={() => answer(false)} class="pill pill-ghost px-5 py-2.5">{o.cancel ?? 'Cancel'}</button>
				<button data-confirm onclick={() => answer(true)} class="pill px-5 py-2.5 {o.danger ? 'bg-bad text-white hover:bg-[#8f1d17]' : 'pill-primary'}">{o.confirm ?? 'OK'}</button>
			</div>
		</div>
	</div>
{/if}

<style>
	.fade {
		animation: fade 0.18s ease-out;
	}
	.pop {
		animation: pop 0.28s var(--ease-out-soft);
	}
	@keyframes fade {
		from { opacity: 0; }
	}
	@keyframes pop {
		from { opacity: 0; transform: translateY(16px) scale(0.98); }
	}
	@media (prefers-reduced-motion: reduce) {
		.fade, .pop { animation: none; }
	}
</style>
