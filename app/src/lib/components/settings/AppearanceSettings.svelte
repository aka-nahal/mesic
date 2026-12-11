<script lang="ts">
	// Settings → Appearance: theme (dark by default, light, follow the system), true black, and the
	// full-screen player's look.
	import { persistSettings, settings } from '$lib/settings.svelte';
	import { theme } from '$lib/theme.svelte';
	import Segmented from '../Segmented.svelte';
	import Row from './Row.svelte';
	import Section from './Section.svelte';
	import VisualizerSettings from './VisualizerSettings.svelte';

	const themes = [
		{ v: 'dark', label: 'Dark' },
		{ v: 'light', label: 'Light' },
		{ v: 'system', label: 'System' }
	] as const;
	function setTheme(v: 'dark' | 'light' | 'system') {
		settings.theme = v;
		persistSettings();
	}
</script>

<Section title="Theme">
	<Row label="Theme" hint={settings.theme === 'system' ? `Follows your device (${theme.mode} now)` : settings.theme === 'dark' ? 'Easy on the eyes, made for the artwork' : 'Bright surfaces for daytime listening'} stack>
		<Segmented name="theme" label="Theme" options={themes} value={settings.theme} onchange={setTheme} class="w-full max-w-sm" />
	</Row>
	<Row label="True black" hint={theme.mode === 'dark' ? 'Pure black backgrounds, kind to OLED screens' : 'Only in the dark theme'} for="set-black">
		<input id="set-black" type="checkbox" role="switch" class="switch" checked={settings.trueBlack} disabled={theme.mode !== 'dark'} onchange={(e) => { settings.trueBlack = e.currentTarget.checked; persistSettings(); }} />
	</Row>
</Section>

<VisualizerSettings />
