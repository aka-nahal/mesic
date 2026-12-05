<script lang="ts">
	// Settings → Streaming & downloads: streaming quality per connection; downloads (app only).
	import { settings } from '$lib/settings.svelte';
	import { downloads } from '$lib/downloads.svelte';
	import { fmtBytes, pickEvictions } from '$lib/dl';
	import Icon from '../Icon.svelte';
	import Segmented from '../Segmented.svelte';
	import Row from './Row.svelte';
	import Section from './Section.svelte';

	const tiers = (['low', 'normal', 'high', 'original'] as const).map((v) => ({ v, label: v }));
	const qualities = [
		{ key: 'wifiTier', label: 'Wi-Fi streaming', hint: 'Higher sounds better and uses more data' },
		{ key: 'mobileTier', label: 'Mobile data streaming', hint: 'Used when the device reports a cellular connection' }
	] as const;
	const limits = [0, 1024, 2048, 5120, 10240, 20480, 51200];
	const dlTiers = ['low', 'normal', 'high'] as const;
	const dl = $derived(downloads.status?.settings);
	let pendingLimit = $state<number | null>(null);
	const evictPreview = $derived(pendingLimit ? pickEvictions(downloads.items, pendingLimit * 1024 * 1024) : []);
</script>

<Section title="Streaming quality">
	{#each qualities as q (q.key)}
		<Row label={q.label} hint={q.hint}>
			<Segmented name={q.key} label={q.label} options={tiers} value={settings[q.key]} onchange={(v) => (settings[q.key] = v)} />
		</Row>
	{/each}
</Section>

{#if dl}
	<Section title="Downloads">
		<a href="/downloads" class="flex items-center gap-3 px-5 py-4 transition-colors hover:bg-frost">
			<span class="grid h-10 w-10 shrink-0 place-items-center rounded-2xl bg-tint text-sea"><Icon name="download" size={22} /></span>
			<span class="min-w-0 flex-1"><span class="block font-bold">Manage downloads</span><span class="block text-sm text-muted">{fmtBytes(downloads.status?.used_bytes ?? 0)} used</span></span>
			<Icon name="chevron" class="text-pink-text" />
		</a>
		<Row label="Download quality" for="set-dl-tier">
			<select id="set-dl-tier" value={dl.tier} onchange={(e) => downloads.setSettings({ tier: e.currentTarget.value as (typeof dlTiers)[number] })} class="rounded-full bg-white px-3 py-1.5 font-semibold capitalize">
				{#each dlTiers as t (t)}<option value={t}>{t}</option>{/each}
			</select>
		</Row>
		<Row label="Download on Wi-Fi only" for="set-dl-wifi">
			<input id="set-dl-wifi" type="checkbox" role="switch" class="switch" checked={dl.wifi_only} onchange={(e) => downloads.setSettings({ wifi_only: e.currentTarget.checked })} />
		</Row>
		<Row label="Auto-download Liked Songs" for="set-dl-liked">
			<input id="set-dl-liked" type="checkbox" role="switch" class="switch" checked={dl.auto_liked} onchange={(e) => downloads.setSettings({ auto_liked: e.currentTarget.checked })} />
		</Row>
		<div>
			<Row label="Storage limit" hint="When full, the oldest downloads make room for new ones" for="set-dl-limit">
				<select id="set-dl-limit" value={dl.limit_mb} onchange={(e) => (pendingLimit = Number(e.currentTarget.value))} class="rounded-full bg-white px-3 py-1.5 font-semibold">
					{#each limits as l (l)}<option value={l}>{l ? fmtBytes(l * 1024 * 1024) : 'No limit'}</option>{/each}
				</select>
			</Row>
			{#if pendingLimit !== null}
				<div class="mx-5 mb-4 rounded-2xl bg-mist p-3 text-sm">
					<p>{evictPreview.length ? `This removes the ${evictPreview.length} oldest download${evictPreview.length === 1 ? '' : 's'} (${fmtBytes(evictPreview.reduce((s, i) => s + i.bytes, 0))}).` : 'Nothing needs to be removed.'} When full, the oldest downloads make room for new ones.</p>
					<div class="mt-2 flex gap-2">
						<button onclick={() => { downloads.setSettings({ limit_mb: pendingLimit ?? 0 }); pendingLimit = null; }} class="pill pill-primary px-4 py-1.5 text-sm">Apply</button>
						<button onclick={() => (pendingLimit = null)} class="pill bg-white px-4 py-1.5 text-sm text-pink-text hover:bg-tint">Cancel</button>
					</div>
				</div>
			{/if}
		</div>
		<p class="px-5 py-4 text-xs text-muted">Downloads are encrypted and only play in Mesic. They keep working offline as long as the app connects to the server every {downloads.status?.checkin_days ?? 30} days.</p>
	</Section>
{/if}
