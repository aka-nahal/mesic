<script lang="ts">
	// What streams now, as a pill: "AUTO · HIGH" (with `detail`: "| AAC 256 kbps"). Opens the sound
	// quality sheet. `label` lets a tight spot ask for the short label or the icon alone.
	import { chipDetail, chipLabel, detail as detailOf, isLossless, qualityIcon, reason } from '$lib/quality';
	import { quality } from '$lib/quality.svelte';
	import { openQuality } from '$lib/ui.svelte';
	import Icon from '../Icon.svelte';

	let {
		dense = false,
		detail = false,
		label = 'full',
		class: cls = ''
	}: { dense?: boolean; detail?: boolean; label?: 'full' | 'short' | 'none'; class?: string } = $props();

	const q = $derived(quality.current);
	const switching = $derived(quality.switching);
	const text = $derived(label === 'none' ? null : chipLabel(q, { switching, short: label === 'short' }));
	const lit = $derived(switching || (q !== null && isLossless(q)));
	const tip = $derived(q ? [detailOf(q), reason(q)].filter(Boolean).join('\n') : 'Streaming quality');
	const showDetail = $derived(detail && q !== null && !switching && label === 'full');
</script>

<button
	type="button"
	onclick={openQuality}
	title={tip}
	aria-label={q ? `Streaming quality: ${detailOf(q)}` : 'Streaming quality'}
	class="chip-q inline-flex shrink-0 items-center rounded-full border whitespace-nowrap transition-colors duration-[160ms]
		{dense ? 'gap-1 px-2 py-[3px]' : 'gap-1.5 px-[11px] py-1.5'}
		{lit ? 'border-accent-strong/60 bg-accent/12 text-accent-strong' : 'border-fg-2/40 text-fg-2 hover:border-fg-2/85 hover:text-fg'} {cls}"
>
	{#if switching}
		<span class="spin inline-block rounded-full border-2 border-current border-t-transparent" style="width: {dense ? 11 : 13}px; height: {dense ? 11 : 13}px"></span>
	{:else}
		<Icon name={qualityIcon(q)} size={dense ? 13 : 15} />
	{/if}
	{#if text}<span class="font-bold uppercase" style="font-size: {dense ? 9.5 : 10.5}px; letter-spacing: 0.9px; line-height: 1">{text}</span>{/if}
	{#if showDetail && q}
		<span class="mx-0.5 h-3 w-px bg-current opacity-40" aria-hidden="true"></span>
		<span class="text-[12px] font-semibold" style="line-height: 1">{chipDetail(q)}</span>
	{/if}
</button>

<style>
	.spin {
		animation: m-spin 0.8s linear infinite;
	}
	@media (prefers-reduced-motion: reduce) {
		.spin {
			animation-duration: 2.4s;
		}
	}
</style>
