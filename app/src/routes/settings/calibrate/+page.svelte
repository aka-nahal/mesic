<script lang="ts">
	import { BEAT_MS, clampLatency, tapOffset } from '$lib/tap';
	import { persistSettings, settings } from '$lib/settings.svelte';
	import { toast } from '$lib/toast.svelte';
	import Icon from '$lib/components/Icon.svelte';

	// 4 count-in clicks, then 16 clicks to tap along with.
	const COUNT_IN = 4;
	const BEATS = 16;
	let phase = $state<'idle' | 'running' | 'done'>('idle');
	let beat = $state(-1);
	let taps = $state<number[]>([]);
	let result = $state<number | null>(null);
	let beats: number[] = [];
	let ctx: AudioContext | null = null;
	let timers: ReturnType<typeof setTimeout>[] = [];

	function click(at: number, accent: boolean) {
		const c = ctx!;
		const osc = c.createOscillator();
		const gain = c.createGain();
		osc.frequency.value = accent ? 1500 : 1000;
		gain.gain.setValueAtTime(0.0001, at);
		gain.gain.exponentialRampToValueAtTime(0.8, at + 0.002);
		gain.gain.exponentialRampToValueAtTime(0.0001, at + 0.05);
		osc.connect(gain).connect(c.destination);
		osc.start(at);
		osc.stop(at + 0.06);
	}

	async function start() {
		stop();
		ctx = new AudioContext();
		await ctx.resume();
		taps = [];
		result = null;
		phase = 'running';
		// Map the audio clock to performance.now(), which tap events use.
		const t0 = ctx.currentTime + 0.3;
		const perf0 = performance.now() + (t0 - ctx.currentTime) * 1000;
		beats = [];
		for (let i = 0; i < COUNT_IN + BEATS; i++) {
			const at = t0 + (i * BEAT_MS) / 1000;
			click(at, i < COUNT_IN || (i - COUNT_IN) % 4 === 0);
			const local = perf0 + i * BEAT_MS;
			if (i >= COUNT_IN) beats.push(local);
			timers.push(setTimeout(() => (beat = i), Math.max(0, local - performance.now())));
		}
		timers.push(setTimeout(finish, perf0 + (COUNT_IN + BEATS) * BEAT_MS - performance.now() + 300));
	}

	function tap(e: Event) {
		if (phase !== 'running' || beat < COUNT_IN - 1) return;
		taps.push(e.timeStamp);
	}

	function finish() {
		result = tapOffset(beats, taps);
		phase = 'done';
		void ctx?.close();
		ctx = null;
	}

	function stop() {
		timers.forEach(clearTimeout);
		timers = [];
		void ctx?.close();
		ctx = null;
		beat = -1;
	}
	$effect(() => stop);

	function saveResult() {
		if (result === null) return;
		settings.latencyMs = clampLatency(result);
		persistSettings();
		toast(`Latency offset set to ${settings.latencyMs} ms`);
		history.back();
	}
	function onKey(e: KeyboardEvent) {
		if (e.code === 'Space' && phase === 'running') {
			e.preventDefault();
			tap(e);
		}
	}
</script>

<svelte:window onkeydown={onKey} />

<div class="flex h-full flex-col px-2 pt-[env(safe-area-inset-top)]">
	<div class="flex items-center gap-2 py-3">
		<button onclick={() => history.back()} aria-label="Back" class="grid h-10 w-10 place-items-center rounded-full text-pink-text transition-colors hover:bg-mist"><Icon name="back" /></button>
		<h1 class="h-display text-3xl">Tap on the beat</h1>
	</div>
	<p class="mb-4 text-sm text-muted">
		Measures how late sound comes out of this device, so Listen together stays in sync. Use the speakers or headphones you'll listen with,
		then tap the big button (or press Space) on every click after the four count-in clicks.
	</p>

	<button
		onpointerdown={tap}
		disabled={phase !== 'running'}
		class="mx-auto my-4 flex aspect-square w-64 max-w-full items-center justify-center rounded-full text-2xl font-bold transition-transform select-none
			{phase === 'running' ? 'bg-primary text-white shadow-pink-lg active:scale-95' : 'bg-mist text-muted'}"
		aria-label="Tap"
	>
		{#if phase === 'running'}{beat < COUNT_IN ? `${COUNT_IN - Math.max(0, beat)}…` : 'Tap'}{:else}Tap{/if}
	</button>

	<div class="mb-4 flex justify-center gap-1" aria-hidden="true">
		{#each Array(BEATS) as _, i (i)}
			<span class="h-2 w-2 rounded-full {beat - COUNT_IN >= i ? 'bg-primary' : 'bg-tint'}"></span>
		{/each}
	</div>
	<p class="mb-4 text-center text-sm text-muted" aria-live="polite">{phase === 'running' ? `${taps.length} taps` : ''}</p>

	{#if phase === 'done'}
		{#if result === null}
			<p class="mb-4 text-center text-warn" role="alert">Not enough taps landed near the clicks. Try again.</p>
		{:else}
			<p class="mb-1 text-center text-4xl font-black tracking-tight text-primary">{result} ms</p>
			<p class="mb-4 text-center text-sm text-muted">{result >= 0 ? 'Sound arrives late on this device' : 'You tapped ahead of the clicks'} (median of {taps.length} taps)</p>
			<button onclick={saveResult} class="mb-2 w-full rounded-full bg-primary py-3 font-semibold text-white transition-colors hover:bg-sea">Use {clampLatency(result)} ms</button>
		{/if}
	{/if}
	<button onclick={start} class="w-full rounded-full bg-mist py-3 font-semibold text-pink-text transition-colors hover:bg-tint">{phase === 'idle' ? 'Start' : 'Try again'}</button>
	<p class="mt-4 text-center text-xs text-muted">Current offset: {settings.latencyMs} ms</p>
</div>
