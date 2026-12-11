<script lang="ts">
	import { fly } from 'svelte/transition';
	import { dismissToast, toasts } from '$lib/toast.svelte';
	import { theme } from '$lib/theme.svelte';
	import { page } from '$app/state';
	import { ui } from '$lib/ui.svelte';
	import Icon from './Icon.svelte';

	// Phone Now Playing covers the dock and has its seek bar and transport at the bottom: toasts
	// raised there (sleep timer, add to playlist...) go to the top, under the sheet's header.
	const top = $derived(!ui.wide && !!page.state.sheet);
</script>

<div class="pointer-events-none fixed inset-x-0 z-[90] flex flex-col items-center gap-2 px-4" style:bottom={top ? undefined : 'calc(var(--dock-h, 0px) + 16px)'} style:top={top ? 'calc(env(safe-area-inset-top) + 60px)' : undefined} aria-live="polite">
	{#each toasts as t (t.id)}
		<div
			role={t.kind === 'error' ? 'alert' : 'status'}
			transition:fly={{ y: theme.reducedMotion ? 0 : top ? -16 : 16, duration: theme.reducedMotion ? 120 : 280 }}
			class="pointer-events-auto flex max-w-[420px] items-center gap-3 rounded-md border border-line bg-raised py-2.5 pr-2.5 pl-3.5 text-[14px] font-semibold text-fg shadow-float"
		>
			<Icon name={t.kind === 'error' ? 'error' : t.kind === 'success' ? 'check-circle' : 'info'} size={20} class={t.kind === 'error' ? 'text-bad' : t.kind === 'success' ? 'text-ok' : 'text-fg-2'} />
			<span class="min-w-0 flex-1 pr-1 break-words">{t.text}</span>
			{#if t.action}
				<button type="button" class="btn btn-secondary h-8 px-3 text-[13px]" onclick={() => (t.action?.run(), dismissToast(t.id))}>{t.action.label}</button>
			{/if}
		</div>
	{/each}
</div>
