<script lang="ts" module>
	/** Moves a node to <body> (so it is outside the shell, which goes inert under a modal). */
	export function portal(node: HTMLElement) {
		document.body.appendChild(node);
		return {
			destroy() {
				node.remove();
			}
		};
	}

	/** Open sheets, newest last: only the top one answers Escape. */
	const stack: symbol[] = [];
</script>

<script lang="ts">
	// Modal surface. Desktop: a centred dialog. Phone: a bottom sheet with a drag handle (drag down
	// to close). Focus moves in and comes back, Tab stays inside, Escape and the scrim close it.
	import { tick, type Snippet } from 'svelte';
	import { fade } from 'svelte/transition';
	import { cubicOut } from 'svelte/easing';
	import { ui } from '$lib/ui.svelte';
	import { theme } from '$lib/theme.svelte';

	let {
		open,
		onclose,
		title,
		width = 'md',
		role = 'dialog',
		describedby,
		initialFocus,
		class: cls = '',
		children,
		footer
	}: {
		open: boolean;
		onclose: () => void;
		title?: string;
		width?: 'sm' | 'md';
		role?: 'dialog' | 'alertdialog';
		describedby?: string;
		/** Selector of the element to focus first (default: the first focusable one). */
		initialFocus?: string;
		class?: string;
		children: Snippet;
		/** Pinned under the scrolling content (actions). */
		footer?: Snippet;
	} = $props();

	const id = `sheet-${Math.random().toString(36).slice(2, 8)}`;
	const key = Symbol('sheet');
	let box = $state<HTMLElement>();
	let returnTo: HTMLElement | null = null;

	$effect(() => {
		if (!open) return;
		returnTo = document.activeElement instanceof HTMLElement ? document.activeElement : null;
		stack.push(key);
		ui.modals++;
		void tick().then(() => {
			const first = (initialFocus && box?.querySelector<HTMLElement>(initialFocus)) || focusables()[0] || box;
			first?.focus({ preventScroll: true });
		});
		return () => {
			const i = stack.indexOf(key);
			if (i >= 0) stack.splice(i, 1);
			ui.modals = Math.max(0, ui.modals - 1);
			const el = returnTo;
			returnTo = null;
			requestAnimationFrame(() => el?.isConnected && el.focus({ preventScroll: true }));
		};
	});

	const focusables = () =>
		box ? [...box.querySelectorAll<HTMLElement>('a[href], button:not(:disabled), input:not(:disabled), select:not(:disabled), textarea:not(:disabled), [tabindex]:not([tabindex="-1"])')].filter((e) => e.offsetParent !== null) : [];

	function onkeydown(e: KeyboardEvent) {
		if (!open || stack.at(-1) !== key) return;
		if (e.key === 'Escape') {
			e.preventDefault();
			e.stopPropagation();
			onclose();
		} else if (e.key === 'Tab') {
			const f = focusables();
			if (!f.length) return e.preventDefault();
			const first = f[0], last = f[f.length - 1];
			if (e.shiftKey && (document.activeElement === first || !box?.contains(document.activeElement))) {
				e.preventDefault();
				last.focus();
			} else if (!e.shiftKey && (document.activeElement === last || !box?.contains(document.activeElement))) {
				e.preventDefault();
				first.focus();
			}
		}
	}

	// ---------- phone: drag down to close ----------
	let dragY = $state(0);
	let drag: { y: number; t: number } | null = null;
	function down(e: PointerEvent) {
		if (ui.wide || e.button !== 0) return;
		drag = { y: e.clientY, t: performance.now() };
		(e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
	}
	function move(e: PointerEvent) {
		if (drag) dragY = Math.max(0, e.clientY - drag.y);
	}
	function up() {
		if (!drag) return;
		const v = dragY / Math.max(1, performance.now() - drag.t);
		const h = box?.offsetHeight ?? 400;
		drag = null;
		if (dragY > h * 0.25 || v > 0.6) onclose();
		dragY = 0;
	}

	function rise(node: Element, { desktop }: { desktop: boolean }) {
		if (theme.reducedMotion) return { duration: 160, css: (t: number) => `opacity: ${t}` };
		return desktop
			? { duration: 280, easing: cubicOut, css: (t: number) => `opacity: ${t}; transform: scale(${0.96 + 0.04 * t})` }
			: { duration: 280, easing: cubicOut, css: (t: number, u: number) => `transform: translateY(${u * 100}%)` };
	}
</script>

<svelte:window onkeydowncapture={onkeydown} />

{#if open}
	<div use:portal class="fixed inset-0 z-[70] flex {ui.wide ? 'items-center justify-center p-6' : 'items-end justify-center pr-[env(safe-area-inset-right)] pl-[env(safe-area-inset-left)]'}">
		<div class="absolute inset-0 bg-overlay" transition:fade={{ duration: 160 }} role="presentation" onclick={onclose}></div>
		<div
			bind:this={box}
			{role}
			aria-modal="true"
			aria-labelledby={title ? `${id}-title` : undefined}
			aria-describedby={describedby}
			tabindex="-1"
			transition:rise={{ desktop: ui.wide }}
			class="relative flex max-h-[90dvh] w-full flex-col border border-line bg-raised text-fg shadow-float outline-none
				{ui.wide ? `rounded-xl ${width === 'sm' ? 'max-w-[440px]' : 'max-w-[560px]'}` : 'max-w-[640px] rounded-t-xl pb-[env(safe-area-inset-bottom)]'} {cls}"
			style={dragY ? `transform: translateY(${dragY}px); transition: none` : undefined}
		>
			{#if !ui.wide}
				<div class="flex shrink-0 touch-none justify-center pt-2.5 pb-1" role="presentation" onpointerdown={down} onpointermove={move} onpointerup={up} onpointercancel={up}>
					<span class="h-1 w-9 rounded-full bg-fg/25"></span>
				</div>
			{/if}
			{#if title}
				<h2 id="{id}-title" class="shrink-0 px-6 {ui.wide ? 'pt-6' : 'pt-2'} pb-3 text-headline" style="font-size: 22px">{title}</h2>
			{/if}
			<div class="min-h-0 flex-1 overflow-y-auto overscroll-contain {title ? '' : ui.wide ? 'pt-6' : 'pt-2'} {footer ? '' : 'pb-6'}">
				{@render children()}
			</div>
			{#if footer}<div class="shrink-0 px-6 pt-3 pb-6">{@render footer()}</div>{/if}
		</div>
	</div>
{/if}
