<script lang="ts">
	// The stage's controls fade away while music plays: after 3 s without input (4 s on touch
	// screens) the top bar and dock hide (450 ms), and the pointer with them. They stay while the
	// pointer is over them, focus is in them, or `hold` is set (the style picker); paused, they
	// always show. Pointer movement (> 4 px), a key, the wheel or a tap brings them back (160 ms);
	// a tap while they're hidden only reveals them, it never presses what lies underneath.
	// Controls mark themselves with `data-chrome`.
	import type { Snippet } from 'svelte';
	import { onDestroy } from 'svelte';

	let {
		active,
		hold = false,
		visible = $bindable(true),
		children,
		class: cls = ''
	}: { active: boolean; hold?: boolean; visible?: boolean; children: Snippet; class?: string } = $props();

	const coarse = typeof matchMedia !== 'undefined' && matchMedia('(pointer: coarse)').matches;
	const AFTER = coarse ? 4000 : 3000;
	let timer: ReturnType<typeof setTimeout> | undefined;
	let over = false;
	let focusIn = false;
	/** Where the pointer was when the controls hid (it must move 4 px from there). */
	let hiddenAt: { x: number; y: number } | null = null;
	let lastPointer: { x: number; y: number } | null = null;
	let swallow = false;

	// Plain copies of the props for timers and DOM events: those can fire while the stage is
	// closing, when reading the parent's values is no longer valid.
	let act = false;
	let held = false;
	let gone = false;
	function schedule() {
		clearTimeout(timer);
		if (gone || !act || held || over || focusIn) return;
		timer = setTimeout(() => {
			if (!gone && act && !held && !over && !focusIn) {
				visible = false;
				hiddenAt = lastPointer;
			}
		}, AFTER);
	}
	export function poke() {
		visible = true;
		schedule();
	}
	/** Phones: a tap on the empty stage hides the controls straight away. */
	export function hideNow() {
		if (!act) return;
		clearTimeout(timer);
		visible = false;
		hiddenAt = lastPointer;
	}
	$effect(() => {
		act = active;
		held = hold;
		if (!act || held) visible = true;
		schedule();
	});
	onDestroy(() => {
		gone = true;
		clearTimeout(timer);
	});

	function chromeAt(t: EventTarget | null) {
		return t instanceof Element && !!t.closest('[data-chrome]');
	}
	function onmove(e: PointerEvent) {
		over = chromeAt(e.target);
		const here = { x: e.clientX, y: e.clientY };
		lastPointer = here;
		if (!visible) {
			if (e.pointerType !== 'mouse') return;
			if (!hiddenAt) hiddenAt = here;
			if (Math.hypot(here.x - hiddenAt.x, here.y - hiddenAt.y) <= 4) return;
		}
		poke();
	}
	function ondown(e: PointerEvent) {
		if (!visible) {
			// Reveal only: the press and the click that follows don't reach the control under it.
			e.preventDefault();
			e.stopPropagation();
			swallow = true;
			poke();
			return;
		}
		poke();
	}
	function onclick(e: MouseEvent) {
		if (swallow) {
			swallow = false;
			e.preventDefault();
			e.stopPropagation();
		}
	}
	function onfocusin(e: FocusEvent) {
		focusIn = chromeAt(e.target);
		if (focusIn) poke();
	}
	function onfocusout(e: FocusEvent) {
		focusIn = chromeAt(e.relatedTarget);
		schedule();
	}
</script>

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div
	class="absolute inset-0 {visible ? '' : 'cursor-none'} {cls}"
	data-chrome-visible={visible}
	onpointermovecapture={onmove}
	onpointerdowncapture={ondown}
	onclickcapture={onclick}
	onpointerleave={() => (over = false)}
	onkeydowncapture={() => poke()}
	onwheelcapture={() => poke()}
	{onfocusin}
	{onfocusout}
>
	{@render children()}
</div>
