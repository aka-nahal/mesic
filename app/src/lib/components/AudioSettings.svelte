<script lang="ts">
	// Crossfade + equalizer settings, applied to the running engine in real time.
	import { playback } from '$lib/playback.svelte';
	import { settings } from '$lib/settings.svelte';
	import { EQ_BANDS, EQ_MAX_DB, EQ_PRESETS, bandLabel, eqGains } from '$lib/player/eq';
	import Row from './settings/Row.svelte';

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

<Row label="Crossfade: {settings.crossfadeS ? `${settings.crossfadeS} s` : 'off (gapless)'}" hint={caps.crossfade ? 'Blend the end of one song into the next' : 'Desktop only'} for="set-crossfade">
	<input id="set-crossfade" type="range" min="0" max="12" step="1" bind:value={settings.crossfadeS} disabled={!caps.crossfade} class="w-44 disabled:opacity-40" />
</Row>

<div>
	<Row label="Equalizer" hint={caps.eq ? undefined : 'Desktop only'} for={caps.eq ? 'set-eq' : undefined}>
		{#if caps.eq}
			<select id="set-eq" bind:value={settings.eqPreset} class="rounded-full bg-white px-3 py-1.5 font-semibold">
				{#each Object.entries(EQ_PRESETS) as [key, p] (key)}<option value={key}>{p.label}</option>{/each}
				<option value="custom">Custom</option>
			</select>
		{/if}
	</Row>
	{#if caps.eq}
		<div class="mx-5 mb-4 flex justify-between gap-1 rounded-2xl bg-frost px-2 py-3">
			{#each EQ_BANDS as hz, i (hz)}
				<label class="flex flex-col items-center gap-1 text-[10px] font-semibold text-muted">
					<span class="tabular-nums">{gains[i] > 0 ? '+' : ''}{gains[i]}</span>
					<input
						type="range"
						min={-EQ_MAX_DB}
						max={EQ_MAX_DB}
						step="1"
						value={gains[i]}
						oninput={(e) => setBand(i, Number(e.currentTarget.value))}
						aria-label="{bandLabel(hz)}Hz gain"
						class="h-24 w-4 accent-primary [direction:rtl] [writing-mode:vertical-lr]"
					/>
					<span>{bandLabel(hz)}</span>
				</label>
			{/each}
		</div>
	{/if}
</div>
