// Reactive artwork palettes for components (heroes, cards): `const pal = usePalette(() => id)`,
// then `style={pal.vars}` on a wrapper gives it `--pal-*` for its own cover.
import { BRAND, cachedPalette, extractPalette, paletteVars, type ArtworkPalette } from './palette';
import { theme } from './theme.svelte';

export function usePalette(coverId: () => string | null | undefined) {
	const s = $state({ palette: (cachedPalette(coverId()) ?? BRAND) as ArtworkPalette });
	$effect(() => {
		const id = coverId();
		let live = true;
		const hit = cachedPalette(id);
		if (hit) s.palette = hit;
		else extractPalette(id).then((p) => live && (s.palette = p));
		return () => {
			live = false;
		};
	});
	return {
		get palette() {
			return s.palette;
		},
		/** `--pal-*` for the current theme, as an inline style. */
		get vars() {
			return paletteVars(s.palette, theme.mode);
		}
	};
}
