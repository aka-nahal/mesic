<script lang="ts">
	// Settings → Appearance → Full screen & visualizer: on/off, the look, calmer motion, and whether
	// full screen takes the whole screen or just the window. Kept on this device.
	import { enterFullscreen } from '$lib/fullscreen.svelte';
	import { playback } from '$lib/playback.svelte';
	import { theme } from '$lib/theme.svelte';
	import { STYLE_LABEL, saveVisualizer, visualizer } from '$lib/visualizer/settings.svelte';
	import StyleTiles from '../fullscreen/StyleTiles.svelte';
	import Icon from '../Icon.svelte';
	import Row from './Row.svelte';
	import Section from './Section.svelte';

	function set<K extends 'on' | 'calm' | 'osFullscreen'>(k: K, v: boolean) {
		visualizer[k] = v;
		saveVisualizer();
	}
</script>

<Section title="Full screen & visualizer" footer="Visuals come from your server's analysis of each song. Songs it hasn't analysed yet get a gentle ambient look.">
	<Row label="Visualizer" hint={visualizer.on ? `${STYLE_LABEL[visualizer.style]} moves with the music behind the artwork` : 'Artwork and colour only'} for="set-vis">
		<input id="set-vis" type="checkbox" role="switch" class="switch" checked={visualizer.on} onchange={(e) => set('on', e.currentTarget.checked)} />
	</Row>
	<Row label="Style" hint="V cycles the looks in full screen" stack>
		<StyleTiles columns={5} />
	</Row>
	<Row label="Reduce motion" hint={theme.reducedMotion ? 'Your system asks for less motion.' : 'Slower, softer movement with no beat pulses'} for="set-calm">
		<input id="set-calm" type="checkbox" role="switch" class="switch" checked={visualizer.calm || theme.reducedMotion} disabled={theme.reducedMotion} onchange={(e) => set('calm', e.currentTarget.checked)} />
	</Row>
	<Row label="Use the whole screen" hint="Off keeps full screen inside this browser window" for="set-osfs">
		<input id="set-osfs" type="checkbox" role="switch" class="switch" checked={visualizer.osFullscreen} onchange={(e) => set('osFullscreen', e.currentTarget.checked)} />
	</Row>
	{#if playback.current}
		<div class="px-5 py-3">
			<button type="button" class="btn btn-secondary" onclick={() => enterFullscreen()}><Icon name="fullscreen" size={20} />Try it now</button>
		</div>
	{/if}
</Section>
