<script lang="ts">
	// Seek bar: a native range input styled as a thin pill (fill in accent, the thumb shows on
	// hover, focus and drag). While dragging the time previews; the seek happens on release.
	import { fmtTime } from '$lib/api';

	let {
		pos,
		duration,
		onseek,
		times = 'inline',
		remaining = false,
		height = 22,
		class: cls = ''
	}: {
		pos: number;
		duration: number;
		onseek: (ms: number) => void;
		/** Times beside the bar, under it, or none. */
		times?: 'inline' | 'below' | 'none';
		/** Right-hand time as time left ("-0:09"). */
		remaining?: boolean;
		/** Height of the hit area in px. */
		height?: number;
		class?: string;
	} = $props();

	let scrub = $state<number | null>(null);
	const shown = $derived(scrub ?? pos);
	const frac = $derived(duration > 0 ? Math.min(1, Math.max(0, shown / duration)) : 0);
	const right = $derived(remaining ? `-${fmtTime(Math.max(0, duration - shown))}` : fmtTime(duration));

	function commit(v: number) {
		scrub = null;
		onseek(v);
	}
</script>

{#snippet bar()}
	<div class="seek group relative flex min-w-0 flex-1 items-center" style="height: {height}px; --frac: {frac * 100}%">
		<div class="track pointer-events-none absolute inset-x-0 rounded-full bg-fg/18">
			<div class="fill h-full rounded-full bg-accent" style="width: var(--frac)"></div>
		</div>
		<div class="thumb pointer-events-none absolute h-3 w-3 -translate-x-1/2 rounded-full bg-fg shadow-card" style="left: var(--frac)"></div>
		<input
			type="range"
			min="0"
			max={Math.max(1, duration)}
			step="1000"
			value={shown}
			oninput={(e) => (scrub = Number(e.currentTarget.value))}
			onchange={(e) => commit(Number(e.currentTarget.value))}
			onblur={() => (scrub = null)}
			onkeydown={(e) => {
				// Keyboard: each step seeks 5 s straight away.
				if (e.key === 'ArrowLeft' || e.key === 'ArrowRight' || e.key === 'ArrowUp' || e.key === 'ArrowDown') {
					e.preventDefault();
					const d = e.key === 'ArrowLeft' || e.key === 'ArrowDown' ? -5000 : 5000;
					commit(Math.max(0, Math.min(duration, pos + d)));
				}
			}}
			aria-label="Seek"
			aria-valuetext="{fmtTime(shown)} of {fmtTime(duration)}"
			class="absolute inset-0 h-full w-full cursor-pointer opacity-0"
			disabled={!duration}
		/>
	</div>
{/snippet}

{#if times === 'inline'}
	<div class="flex w-full items-center gap-2 {cls}">
		<span class="numeric w-10 shrink-0 text-right">{fmtTime(shown)}</span>
		{@render bar()}
		<span class="numeric w-10 shrink-0">{right}</span>
	</div>
{:else if times === 'below'}
	<div class="w-full {cls}">
		{@render bar()}
		<div class="numeric mt-1 flex justify-between"><span>{fmtTime(shown)}</span><span>{right}</span></div>
	</div>
{:else}
	<div class="flex w-full {cls}">{@render bar()}</div>
{/if}

<style>
	.track {
		height: 4px;
		top: 50%;
		transform: translateY(-50%);
		transition: height var(--dur-fast);
	}
	.thumb {
		top: 50%;
		margin-top: -6px;
		opacity: 0;
		transition: opacity var(--dur-fast);
	}
	.seek:hover .track,
	.seek:has(input:focus-visible) .track,
	.seek:has(input:active) .track {
		height: 6px;
	}
	.seek:hover .thumb,
	.seek:has(input:focus-visible) .thumb,
	.seek:has(input:active) .thumb {
		opacity: 1;
	}
	.seek:has(input:focus-visible) {
		outline: 2px solid var(--m-accent);
		outline-offset: 2px;
		border-radius: 999px;
	}
	@media (pointer: coarse) {
		.thumb {
			opacity: 1;
		}
	}
</style>
