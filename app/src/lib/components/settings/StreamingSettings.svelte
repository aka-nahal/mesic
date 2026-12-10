<script lang="ts">
	// Settings → Streaming: streaming quality per connection.
	import { settings } from '$lib/settings.svelte';
	import Segmented from '../Segmented.svelte';
	import Row from './Row.svelte';
	import Section from './Section.svelte';

	const tiers = (['low', 'normal', 'high', 'original'] as const).map((v) => ({ v, label: v }));
	const qualities = [
		{ key: 'wifiTier', label: 'Wi-Fi streaming', hint: 'Higher sounds better and uses more data' },
		{ key: 'mobileTier', label: 'Mobile data streaming', hint: 'Used when the device reports a cellular connection' }
	] as const;
</script>

<Section title="Streaming quality">
	{#each qualities as q (q.key)}
		<Row label={q.label} hint={q.hint}>
			<Segmented name={q.key} label={q.label} options={tiers} value={settings[q.key]} onchange={(v) => (settings[q.key] = v)} />
		</Row>
	{/each}
</Section>
