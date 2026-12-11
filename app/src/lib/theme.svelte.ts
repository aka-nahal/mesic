// Theme (dark by default, light, follow the system; true black) and the playing track's artwork
// palette. Applied as attributes and `--pal-*` properties on <html>: see app.css.
import { BRAND, extractPalette, paletteEntries, type ArtworkPalette, type PaletteMode } from './palette';
import { playback } from './playback.svelte';
import { settings } from './settings.svelte';

const media = (q: string) => (typeof matchMedia === 'undefined' ? null : matchMedia(q));

export const theme = $state({
	/** The theme in use (System resolved). */
	mode: 'dark' as PaletteMode,
	/** The system asks for less motion. */
	reducedMotion: media('(prefers-reduced-motion: reduce)')?.matches ?? false,
	/** Palette of the playing track's artwork (brand when nothing plays). */
	nowPalette: BRAND as ArtworkPalette,
	init
});

/** The theme `choice` means with the system preference `systemLight`. */
export const resolveTheme = (choice: string, systemLight: boolean): PaletteMode => (choice === 'light' || (choice === 'system' && systemLight) ? 'light' : 'dark');

let started = false;
function init() {
	if (started || typeof document === 'undefined') return;
	started = true;
	const light = media('(prefers-color-scheme: light)');
	const motion = media('(prefers-reduced-motion: reduce)');
	let systemLight = $state(light?.matches ?? false);
	light?.addEventListener('change', (e) => (systemLight = e.matches));
	motion?.addEventListener('change', (e) => (theme.reducedMotion = e.matches));

	$effect.root(() => {
		$effect(() => {
			const mode = resolveTheme(settings.theme, systemLight);
			theme.mode = mode;
			const html = document.documentElement;
			html.dataset.theme = mode;
			if (mode === 'dark' && settings.trueBlack) html.dataset.black = '';
			else delete html.dataset.black;
			// The browser chrome follows the page background.
			const bg = getComputedStyle(html).getPropertyValue('--m-bg').trim();
			document.querySelector('meta[name="theme-color"]')?.setAttribute('content', bg || (mode === 'dark' ? '#09090B' : '#FBFAFB'));
		});

		// The playing track's palette, cross-faded by the registered --pal-* properties.
		let want: string | null | undefined;
		$effect(() => {
			const id = playback.current?.cover_id ?? null;
			want = id;
			extractPalette(id).then((p) => {
				if (want === id) theme.nowPalette = p;
			});
		});
		$effect(() => {
			const style = document.documentElement.style;
			for (const [k, v] of paletteEntries(theme.nowPalette, theme.mode)) style.setProperty(k, v);
		});
	});
}
