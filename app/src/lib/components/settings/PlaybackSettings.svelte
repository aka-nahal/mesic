<script lang="ts">
	// Settings → Playback: volume and the sleep timer.
	import { playback } from '$lib/playback.svelte';
	import { settings } from '$lib/settings.svelte';
	import Icon from '../Icon.svelte';
	import Row from './Row.svelte';
	import Section from './Section.svelte';

	const sleepOptions = [15, 30, 45, 60];
	let picked = $state<number | null>(null);
	const minutes = $derived(typeof playback.sleep === 'number' ? picked : null);
	function sleepFor(m: number | 'track' | null) {
		picked = typeof m === 'number' ? m : null;
		playback.setSleep(m);
	}
	const pct = $derived(Math.round(settings.volume * 100));
	const sleepHint = $derived(
		typeof playback.sleep === 'number'
			? `Stops at ${new Date(playback.sleep).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}`
			: playback.sleep === 'track'
				? 'Stops when this song ends'
				: 'Off'
	);
</script>

<Section title="Sound">
	<Row label="Volume" hint="{pct} %" for="set-volume" icon={pct === 0 ? 'volume-off' : pct < 50 ? 'volume-down' : 'volume-up'}>
		<input id="set-volume" type="range" min="0" max="1" step="0.01" value={settings.volume} oninput={(e) => playback.setVolume(Number(e.currentTarget.value))} class="range w-36 sm:w-48" style="--fill: {pct}%" />
	</Row>
</Section>

<Section title="Sleep timer">
	<Row label="Stop the music after" hint={sleepHint} icon="moon" stack>
		<div class="flex flex-wrap gap-2">
			{#each sleepOptions as m (m)}
				<button type="button" class="chip" aria-pressed={minutes === m} onclick={() => sleepFor(m)}>{m} min</button>
			{/each}
			<button type="button" class="chip" aria-pressed={playback.sleep === 'track'} onclick={() => sleepFor('track')}>End of song</button>
			{#if playback.sleep !== null}
				<button type="button" class="chip" onclick={() => sleepFor(null)}><Icon name="close" size={16} />Turn off</button>
			{/if}
		</div>
	</Row>
</Section>

<style>
	.range {
		appearance: none;
		height: 24px;
		background: transparent;
		cursor: pointer;
	}
	.range::-webkit-slider-runnable-track {
		height: 4px;
		border-radius: 999px;
		background: linear-gradient(90deg, var(--m-accent) var(--fill), var(--m-high) var(--fill));
	}
	.range::-moz-range-track {
		height: 4px;
		border-radius: 999px;
		background: linear-gradient(90deg, var(--m-accent) var(--fill), var(--m-high) var(--fill));
	}
	.range::-webkit-slider-thumb {
		appearance: none;
		width: 16px;
		height: 16px;
		margin-top: -6px;
		border-radius: 999px;
		background: #fff;
		box-shadow: 0 1px 4px rgb(0 0 0 / 0.4);
	}
	.range::-moz-range-thumb {
		width: 16px;
		height: 16px;
		border: none;
		border-radius: 999px;
		background: #fff;
		box-shadow: 0 1px 4px rgb(0 0 0 / 0.4);
	}
</style>
