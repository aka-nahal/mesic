<script lang="ts">
	// The quality selector (the app's quality sheet): what streams now and why, a tab per network
	// with five choices each, and the data saver. Changes apply to the playing song at once.
	// Used by the quality sheet and Settings → Sound quality.
	import {
		CHOICES,
		NETWORK_LABEL,
		choiceBitrateLabel,
		choiceDescription,
		choiceLabel,
		dataPerHourLabel,
		detail,
		isLossless,
		qualityIcon,
		reason,
		resolveTier,
		TIER_LABEL,
		type NetworkKind,
		type TierChoice
	} from '$lib/quality';
	import { choiceFor, quality, setChoice, setDataSaver } from '$lib/quality.svelte';
	import { settings } from '$lib/settings.svelte';
	import Icon from '../Icon.svelte';

	let { padded = true }: { /** Horizontal padding for sheets (off when embedded in a card). */ padded?: boolean } = $props();

	const live = $derived(quality.network);
	let tab = $state<NetworkKind>(quality.network);
	const q = $derived(quality.current);
	const uid = `q-${Math.random().toString(36).slice(2, 7)}`;

	const hint = $derived(
		tab === 'mobile' && !quality.networkKnown
			? "This browser doesn't say which network it's on, so your Wi-Fi choice applies."
			: tab === live
				? `You're on ${NETWORK_LABEL[tab]} now: a change applies to this song straight away.`
				: `Used whenever you are on ${NETWORK_LABEL[tab].toLowerCase()}.`
	);
	const sub = $derived(
		!q
			? ''
			: reason(q) ??
					(isLossless(q)
						? 'Bit-perfect copy of your file.'
						: `${q.choice === 'auto' ? `Auto picked ${TIER_LABEL[q.tier]}` : `${TIER_LABEL[q.tier]} quality`} · ${dataPerHourLabel(q.tier, q.kbps)}`)
	);
	const lossless = $derived(q !== null && isLossless(q) && !quality.switching);

	/** Tabs: arrows (and Home/End) move between Wi-Fi and Mobile data; one tab stop for the pair. */
	const NETS = ['wifi', 'mobile'] as const;
	function tabKey(e: KeyboardEvent) {
		const i = NETS.indexOf(tab);
		const to = e.key === 'ArrowRight' ? (i + 1) % NETS.length : e.key === 'ArrowLeft' ? (i + NETS.length - 1) % NETS.length : e.key === 'Home' ? 0 : e.key === 'End' ? NETS.length - 1 : -1;
		if (to < 0) return;
		e.preventDefault();
		tab = NETS[to];
		document.getElementById(`${uid}-tab-${tab}`)?.focus();
	}

	function data(c: TierChoice, network: NetworkKind) {
		if (c === 'auto') return `Up to ${dataPerHourLabel(resolveTier('auto', network)).replace('≈ ', '')}`;
		return dataPerHourLabel(c, c === 'original' && q?.tier === 'original' ? q.kbps : null);
	}
</script>

<div class="flex flex-col gap-4 {padded ? 'px-6' : ''}">
	<!-- Now streaming -->
	<div class="flex items-center gap-4 rounded-lg border p-4 {lossless ? 'border-accent/55' : 'border-line'}" style={lossless ? 'background: linear-gradient(120deg, rgb(212 42 108 / .28), rgb(123 92 255 / .16))' : 'background: color-mix(in srgb, var(--m-fg) 4%, transparent)'}>
		<span class="grid h-12 w-12 shrink-0 place-items-center rounded-full {lossless ? 'bg-accent text-on-accent' : 'bg-high text-accent-strong'}"><Icon name={qualityIcon(q)} size={24} /></span>
		<div class="min-w-0 flex-1" aria-live="polite">
			<p class="eyebrow">{!q ? 'Nothing playing' : quality.switching ? 'Switching quality…' : `Now streaming · ${NETWORK_LABEL[q.network]}`}</p>
			<p class="mt-1 text-[16px] leading-tight font-extrabold">{q ? detail(q) : 'Play something to see its quality'}</p>
			{#if sub}<p class="mt-1 text-caption {q && reason(q) ? 'text-warn' : 'text-fg-2'}">{sub}</p>{/if}
		</div>
	</div>

	<!-- Network tabs -->
	<div>
		<div class="seg flex w-full" role="tablist" aria-label="Network">
			{#each NETS as n (n)}
				<button type="button" role="tab" id="{uid}-tab-{n}" aria-selected={tab === n} aria-controls="{uid}-panel" tabindex={tab === n ? 0 : -1} class="seg-option" onclick={() => (tab = n)} onkeydown={tabKey}>
					<Icon name={n === 'wifi' ? 'wifi' : 'cellular'} size={18} />{NETWORK_LABEL[n]}
					{#if n === live && q}<span class="pulse h-[7px] w-[7px] rounded-full bg-accent" title="In use now"><span class="sr-only">(in use now)</span></span>{/if}
				</button>
			{/each}
		</div>
		<p class="mt-2 text-center text-caption text-fg-2">{hint}</p>
	</div>

	<!-- Choices -->
	<div id="{uid}-panel" role="radiogroup" aria-labelledby="{uid}-tab-{tab}" class="-mx-3 flex flex-col gap-1">
		{#each CHOICES as c (c)}
			{@const available = c !== 'original' || quality.originalAllowed}
			{@const selected = choiceFor(tab) === c}
			{@const playing = !!q && !quality.switching && tab === live && q.choice === c}
			{@const dimmed = tab === 'mobile' && settings.quality.dataSaver && !selected}
			<label
				class="row flex cursor-pointer items-start gap-3 rounded-md border px-3 py-3 transition-colors duration-[160ms]
					{selected ? 'border-accent/55 bg-accent/10' : 'border-transparent hover:bg-fg/5'} {available ? '' : 'cursor-default'}"
				style={dimmed ? 'opacity: .55' : undefined}
			>
				<input type="radio" name="{uid}-{tab}" class="sr-only" checked={selected} disabled={!available} onchange={() => setChoice(tab, c)} />
				<span class="radio mt-0.5 grid h-5 w-5 shrink-0 place-items-center rounded-full border-2 {selected ? 'border-accent' : 'border-fg-3'} {available ? '' : 'opacity-50'}" aria-hidden="true">
					{#if selected}<span class="h-2.5 w-2.5 rounded-full bg-accent"></span>{/if}
				</span>
				<span class="min-w-0 flex-1">
					<span class="flex flex-wrap items-center gap-x-2 gap-y-1">
						<span class="text-[15px] font-semibold {available ? 'text-fg' : 'text-fg-3'}">{choiceLabel(c)}</span>
						<span class="text-caption text-fg-3">{choiceBitrateLabel(c)}</span>
						{#if c === 'auto'}<span class="tag text-fg-2">= {TIER_LABEL[resolveTier('auto', tab)]}</span>{/if}
						{#if !available}<span class="tag text-warn">Not on this server</span>{/if}
						{#if playing}<span class="tag text-accent-strong">Playing</span>{/if}
						{#if c === 'original' && available}<span class="tag text-accent-strong">Lossless sources</span>{/if}
					</span>
					<span class="mt-1 block text-body-sm {available ? 'text-fg-2' : 'text-fg-3'}">{available ? choiceDescription(c) : 'The server admin has turned original-quality streaming off.'}</span>
				</span>
				<span class="w-[104px] shrink-0 text-right text-caption leading-[1.3] {available ? 'text-fg-2' : 'text-fg-3'}">
					{data(c, tab).replace(' per hour', '')}{#if data(c, tab).endsWith(' per hour')}<br /><span class="text-fg-3">per hour</span>{/if}
				</span>
			</label>
		{/each}
	</div>

	<!-- Data saver -->
	<label class="flex cursor-pointer items-center gap-4 rounded-md border border-line px-4 py-3">
		<span class="min-w-0 flex-1">
			<span class="block text-body-strong">Data saver</span>
			<span class="mt-0.5 block text-body-sm text-fg-2">Keep mobile data at Low (96 kbps, about 43 MB an hour), whatever is picked above.</span>
		</span>
		<input type="checkbox" role="switch" class="switch" checked={settings.quality.dataSaver} onchange={(e) => setDataSaver(e.currentTarget.checked)} />
	</label>

	<p class="flex items-start gap-2 text-caption text-fg-2">
		<Icon name="info" size={16} class="mt-px text-fg-3" />Changes apply at once: the song keeps playing from where it was. Each network remembers its own choice.
	</p>
</div>

<style>
	.row:has(input:focus-visible) {
		outline: 2px solid var(--m-accent);
		outline-offset: 1px;
	}
	.pulse {
		animation: m-pulse 1.6s ease-in-out infinite;
	}
	@media (prefers-reduced-motion: reduce) {
		.pulse {
			animation: none;
		}
	}
</style>
