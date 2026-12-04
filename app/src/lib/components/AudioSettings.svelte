<script lang="ts">
	// Crossfade + equalizer settings, applied to the running engine in real time.
	import { playback } from '$lib/playback.svelte';
	import { settings } from '$lib/settings.svelte';
	import { EQ_BANDS, EQ_MAX_DB, EQ_PRESETS, bandLabel, eqGains } from '$lib/player/eq';

	const caps = $derived(playback.caps);
	const gains = $derived(eqGains(settings.eqPreset, settings.eqCustom));

	function setBand(i: number, db: number) {
		const g = [...gains];
		g[i] = db;
		settings.eqCustom = g;
		settings.eqPreset = 'custom';
	}

	$effect(() => {
		void settings.crossfadeS;
		void gains;
		void playback.applyAudio();
	});
</script>

<label class="flex items-center justify-between gap-4">
	<span>Crossfade: {settings.crossfadeS ? `${settings.crossfadeS} s` : 'off (gapless)'}
		{#if !caps.crossfade}<span class="block text-xs text-neutral-500">Desktop only</span>{/if}
	</span>
	<input type="range" min="0" max="12" step="1" bind:value={settings.crossfadeS} disabled={!caps.crossfade} class="w-40" />
</label>

<div class="space-y-3">
	<label class="flex items-center justify-between gap-4">Equalizer
		{#if caps.eq}
			<select bind:value={settings.eqPreset} class="rounded bg-neutral-900 px-2 py-1">
				{#each Object.entries(EQ_PRESETS) as [key, p] (key)}<option value={key}>{p.label}</option>{/each}
				<option value="custom">Custom</option>
			</select>
		{:else}
			<span class="text-sm text-neutral-500">Desktop only</span>
		{/if}
	</label>
	{#if caps.eq}
		<div class="flex justify-between gap-1">
			{#each EQ_BANDS as hz, i (hz)}
				<label class="flex flex-col items-center gap-1 text-[10px] text-neutral-400">
					<span class="tabular-nums">{gains[i] > 0 ? '+' : ''}{gains[i]}</span>
					<input
						type="range"
						min={-EQ_MAX_DB}
						max={EQ_MAX_DB}
						step="1"
						value={gains[i]}
						oninput={(e) => setBand(i, Number(e.currentTarget.value))}
						aria-label="{bandLabel(hz)}Hz gain"
						class="h-24 w-4 accent-lime-400 [direction:rtl] [writing-mode:vertical-lr]"
					/>
					<span>{bandLabel(hz)}</span>
				</label>
			{/each}
		</div>
	{/if}
</div>
