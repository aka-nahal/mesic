<script lang="ts">
	// "Sound quality" sheet (one instance in the layout; QualityChip and openQuality() open it).
	import { refreshOriginalAllowed } from '$lib/quality.svelte';
	import { ui } from '$lib/ui.svelte';
	import Sheet from '../Sheet.svelte';
	import QualityPanel from './QualityPanel.svelte';

	$effect(() => {
		if (ui.qualityOpen) void refreshOriginalAllowed();
	});
</script>

<Sheet open={ui.qualityOpen} onclose={() => (ui.qualityOpen = false)} title="Sound quality" width="md">
	<QualityPanel />
</Sheet>
