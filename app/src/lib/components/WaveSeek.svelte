<script lang="ts">
	// Bars seekbar. There is no real waveform data: the bar heights are a decorative pattern
	// seeded from the track id (same track, same shape). A real, invisible range input on top
	// does the seeking (keyboard, drag, click) and carries the accessible name.
	import { fmtTime } from '$lib/api';

	let {
		seed,
		pos,
		duration,
		onseek,
		bars = 72,
		times = true,
		height = 48,
		class: cls = ''
	}: {
		seed: number | string | undefined;
		pos: number;
		duration: number;
		onseek: (ms: number) => void;
		bars?: number;
		times?: boolean;
		/** Height of the bars in px. */
		height?: number;
		class?: string;
	} = $props();

	/** Value shown while the user drags (seeking happens on release). */
	let scrub = $state<number | null>(null);
	const shown = $derived(scrub ?? pos);
	const frac = $derived(duration > 0 ? Math.min(1, Math.max(0, shown / duration)) : 0);

	function hash(s: string) {
		let h = 2166136261;
		for (let i = 0; i < s.length; i++) h = Math.imul(h ^ s.charCodeAt(i), 16777619);
		return h >>> 0;
	}
	const heights = $derived.by(() => {
		let a = hash(String(seed ?? 'mesic')) || 1;
		const rand = () => {
			// mulberry32
			a = (a + 0x6d2b79f5) | 0;
			let t = Math.imul(a ^ (a >>> 15), 1 | a);
			t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
			return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
		};
		const raw = Array.from({ length: bars }, rand);
		return raw.map((_, i) => {
			// smooth with the neighbours, then shape a soft intro and outro
			const v = (raw[i] * 2 + (raw[i - 1] ?? raw[i]) + (raw[i + 1] ?? raw[i])) / 4;
			const x = i / (bars - 1);
			const env = Math.min(1, x * 6, (1 - x) * 5) * 0.55 + 0.45;
			return Math.round((0.18 + v * 0.82 * env) * 100);
		});
	});
</script>

<div class={cls}>
	<div class="wave relative" style="height: {height}px">
		<div class="flex h-full items-center gap-[2px]" aria-hidden="true">
			{#each heights as h, i (i)}
				<span class="min-w-[2px] flex-1 rounded-full transition-colors duration-200 {i / bars < frac ? 'bg-primary' : 'bg-primary/25'}" style="height: {h}%"></span>
			{/each}
		</div>
		<input
			type="range"
			min="0"
			max={duration}
			step="1000"
			value={shown}
			oninput={(e) => (scrub = Number(e.currentTarget.value))}
			onchange={(e) => {
				onseek(Number(e.currentTarget.value));
				scrub = null;
			}}
			onblur={() => (scrub = null)}
			aria-label="Seek"
			aria-valuetext="{fmtTime(shown)} of {fmtTime(duration)}"
			class="absolute inset-0 h-full w-full cursor-pointer opacity-0"
		/>
	</div>
	{#if times}
		<div class="mt-1.5 flex justify-between text-xs font-semibold text-muted tabular-nums"><span>{fmtTime(shown)}</span><span>{fmtTime(duration)}</span></div>
	{/if}
</div>

<style>
	.wave:has(input:focus-visible) {
		outline: 3px solid var(--color-primary);
		outline-offset: 4px;
		border-radius: 10px;
	}
</style>
