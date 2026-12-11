<script lang="ts" module>
	import type { IconName } from './Icon.svelte';
	export interface MenuItem {
		label: string;
		icon?: IconName;
		href?: string;
		onclick?: () => void;
		danger?: boolean;
		disabled?: boolean;
	}
</script>

<script lang="ts">
	// Action menu. Desktop: a popover under its trigger (arrow keys, Escape, a click outside closes).
	// Phone: the same items in a bottom Sheet. Renders its own icon button unless `anchor` is given
	// (then the caller opens it with `bind:open`).
	import { tick } from 'svelte';
	import { ui } from '$lib/ui.svelte';
	import Icon from './Icon.svelte';
	import Sheet, { portal } from './Sheet.svelte';

	let {
		items,
		label = 'More options',
		icon = 'more',
		size = 22,
		triggerClass = 'icon-btn',
		title,
		open = $bindable(false),
		anchor = null
	}: {
		items: MenuItem[];
		label?: string;
		icon?: IconName;
		size?: number;
		triggerClass?: string;
		/** Title of the phone sheet. */
		title?: string;
		open?: boolean;
		/** Position the popover at this element instead of rendering a trigger. */
		anchor?: HTMLElement | null;
	} = $props();

	let trigger = $state<HTMLButtonElement>();
	let pop = $state<HTMLElement>();
	let pos = $state({ top: 0, left: 0, up: false });
	const at = $derived(anchor ?? trigger ?? null);
	const shown = $derived(items.filter((i) => i));

	async function place() {
		await tick();
		if (!at || !pop) return;
		const r = at.getBoundingClientRect();
		const w = pop.offsetWidth, h = pop.offsetHeight;
		const up = r.bottom + h + 8 > innerHeight && r.top - h - 8 > 0;
		pos = { top: up ? r.top - h - 6 : r.bottom + 6, left: Math.max(8, Math.min(innerWidth - w - 8, r.right - w)), up };
		pop.querySelector<HTMLElement>('[role="menuitem"]:not([aria-disabled="true"])')?.focus();
	}
	$effect(() => {
		if (open && ui.wide) void place();
	});

	function close(refocus = true) {
		open = false;
		if (refocus) at?.focus({ preventScroll: true });
	}
	function run(i: MenuItem) {
		if (i.disabled) return;
		close(!i.href);
		i.onclick?.();
	}
	function onkeydown(e: KeyboardEvent) {
		const list = [...(pop?.querySelectorAll<HTMLElement>('[role="menuitem"]:not([aria-disabled="true"])') ?? [])];
		const i = list.indexOf(document.activeElement as HTMLElement);
		if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
			e.preventDefault();
			const n = list.length;
			list[(i + (e.key === 'ArrowDown' ? 1 : -1) + n) % n]?.focus();
		} else if (e.key === 'Home' || e.key === 'End') {
			e.preventDefault();
			list[e.key === 'Home' ? 0 : list.length - 1]?.focus();
		} else if (e.key === 'Escape') {
			e.preventDefault();
			e.stopPropagation();
			close();
		} else if (e.key === 'Tab') close(false);
	}
	function outside(e: PointerEvent) {
		if (!open || !ui.wide) return;
		const t = e.target as Node;
		if (pop?.contains(t) || at?.contains(t)) return;
		close(false);
	}
</script>

<svelte:window onpointerdowncapture={outside} onresize={() => open && ui.wide && close(false)} />

{#if !anchor}
	<button bind:this={trigger} type="button" class={triggerClass} aria-label={label} aria-haspopup="menu" aria-expanded={open} onclick={() => (open = !open)}>
		<Icon name={icon} {size} />
	</button>
{/if}

{#if open && ui.wide}
	<div
		use:portal
		bind:this={pop}
		role="menu"
		aria-label={label}
		tabindex="-1"
		{onkeydown}
		class="menu fixed z-[80] max-h-[min(70vh,480px)] min-w-[220px] overflow-y-auto rounded-md border border-line bg-raised p-1.5 text-fg shadow-float"
		style="top: {pos.top}px; left: {pos.left}px"
	>
		{#each shown as i (i.label)}
			{@render item(i)}
		{/each}
	</div>
{/if}

{#if !ui.wide}
	<Sheet open={open} onclose={() => close()} {title} width="sm">
		<div role="menu" aria-label={label} class="px-2">
			{#each shown as i (i.label)}
				{@render item(i)}
			{/each}
		</div>
	</Sheet>
{/if}

{#snippet item(i: MenuItem)}
	{#if i.href && !i.disabled}
		<a role="menuitem" href={i.href} onclick={() => run(i)} class="mi {i.danger ? 'text-bad' : ''}">
			{#if i.icon}<Icon name={i.icon} size={20} class={i.danger ? '' : 'text-fg-2'} />{/if}<span class="truncate">{i.label}</span>
		</a>
	{:else}
		<button type="button" role="menuitem" aria-disabled={i.disabled || undefined} tabindex="-1" onclick={() => run(i)} class="mi {i.danger ? 'text-bad' : ''} {i.disabled ? 'opacity-40' : ''}">
			{#if i.icon}<Icon name={i.icon} size={20} class={i.danger ? '' : 'text-fg-2'} />{/if}<span class="truncate">{i.label}</span>
		</button>
	{/if}
{/snippet}

<style>
	.mi {
		display: flex;
		width: 100%;
		align-items: center;
		gap: 12px;
		min-height: 40px;
		padding: 0 12px;
		border-radius: var(--radius-sm);
		font-size: 14px;
		font-weight: 600;
		text-align: left;
		outline: none;
	}
	.mi:hover,
	.mi:focus-visible {
		background: color-mix(in srgb, var(--m-fg) 8%, transparent);
	}
	:global(.menu) {
		animation: m-pop var(--dur-fast) var(--ease-emphasized);
	}
	@media (pointer: coarse) {
		.mi {
			min-height: 48px;
		}
	}
	@media (prefers-reduced-motion: reduce) {
		:global(.menu) {
			animation: none;
		}
	}
</style>
