<script lang="ts">
	// Settings → Playback: volume, crossfade and equalizer, sleep timer.
	import { playback } from '$lib/playback.svelte';
	import { settings } from '$lib/settings.svelte';
	import AudioSettings from '../AudioSettings.svelte';
	import Row from './Row.svelte';
	import Section from './Section.svelte';

	const sleepOptions = [15, 30, 45, 60];
	const chip = 'rounded-full px-3.5 py-1.5 text-sm font-bold transition-colors disabled:opacity-50';
</script>

<Section title="Sound">
	<Row label="Volume" for="set-volume">
		<input id="set-volume" type="range" min="0" max="1" step="0.01" value={settings.volume} oninput={(e) => playback.setVolume(Number(e.currentTarget.value))} class="w-44" />
	</Row>
	<AudioSettings />
</Section>

<Section title="Sleep timer">
	<Row label="Stop the music after" hint={!playback.sleepAvailable ? 'Music is playing on another device; set the sleep timer there.' : typeof playback.sleep === 'number' ? `Stops at ${new Date(playback.sleep).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}` : playback.sleep === 'track' ? 'Stops when this song ends' : 'Off'} stack>
		<div class="flex flex-wrap gap-2">
			{#each sleepOptions as m (m)}
				<button onclick={() => playback.setSleep(m)} disabled={!playback.sleepAvailable} class="{chip} bg-mist text-pink-text hover:bg-tint">{m} min</button>
			{/each}
			<button onclick={() => playback.setSleep('track')} disabled={!playback.sleepAvailable} aria-pressed={playback.sleep === 'track'} class="{chip} {playback.sleep === 'track' ? 'bg-primary text-white' : 'bg-mist text-pink-text hover:bg-tint'}">End of track</button>
			{#if playback.sleep !== null}<button onclick={() => playback.setSleep(null)} class="{chip} bg-mist text-pink-text hover:bg-tint">Off</button>{/if}
		</div>
	</Row>
</Section>
