<script lang="ts">
	// Settings → Group play (app only): this device's output latency for Listen together.
	import { persistSettings, settings } from '$lib/settings.svelte';
	import { LATENCY_MAX, LATENCY_MIN } from '$lib/tap';
	import Icon from '../Icon.svelte';
	import Row from './Row.svelte';
	import Section from './Section.svelte';

	function setLatency(v: number) {
		settings.latencyMs = v;
		persistSettings();
	}
</script>

<Section title="Sync">
	<Row label="Latency offset: {settings.latencyMs} ms" hint="Plays this much earlier to stay in sync in Listen together" for="set-latency">
		<input id="set-latency" type="range" min={LATENCY_MIN} max={LATENCY_MAX} step="5" value={settings.latencyMs} onchange={(e) => setLatency(Number(e.currentTarget.value))} class="w-44" />
	</Row>
	<a href="/settings/calibrate" class="flex items-center gap-3 px-5 py-4 transition-colors hover:bg-frost">
		<span class="grid h-10 w-10 shrink-0 place-items-center rounded-2xl bg-tint text-sea"><Icon name="timer" size={22} /></span>
		<span class="min-w-0 flex-1"><span class="block font-bold">Calibrate: tap on the beat</span><span class="block text-sm text-muted">Measures how late sound comes out of this device</span></span>
		<Icon name="chevron" class="text-pink-text" />
	</a>
</Section>
<p class="px-1 text-sm text-muted">Start or join a session from <a href="/group" class="font-semibold text-pink-text hover:text-sea">Group session</a>.</p>
