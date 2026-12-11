// App-wide UI state: the Now Playing view and the shell width.
import { pushState } from '$app/navigation';
import { page } from '$app/state';
import type { Track } from './types';

export type SheetTab = 'art' | 'lyrics' | 'queue';

export const ui = $state({
	/** What Now Playing shows: the song ('art'), lyrics or up next (phone tabs; desktop side panel never 'art'). */
	sheetTab: 'art' as SheetTab,
	/** Pixels the mini player has been dragged up while opening the sheet; null when not dragging. */
	sheetPeek: null as number | null,
	/** Desktop shell (900px and up): sidebar, content panel, player bar. */
	wide: false,
	/** Wide desktop (1280px and up): roomier sidebar and side panels. */
	wider: false,
	/** A phone held sideways (landscape and under 500 px tall). */
	phoneLandscape: false,
	/** Open modal sheets (Sheet.svelte); the layout makes the shell inert while any is open. */
	modals: 0,
	/** Tracks the "Add to playlist" sheet is open for (null: closed). */
	addTo: null as Track[] | null,
	/** The quality sheet is open. */
	qualityOpen: false,
	/** Desktop content panel: a collection header's palette wash, as inline style (see usePanelWash). */
	panelWash: null as string | null
});

/**
 * Paints a header's wash (`style`: --pal-* vars, background-image, background-size) on the desktop
 * content panel itself, under the scrollbar gutter too, so a full-bleed header reaches the panel's
 * right edge. Call during component init; it clears itself when the component goes.
 */
export function usePanelWash(style: () => string | null) {
	$effect(() => {
		const v = ui.wide ? style() : null;
		if (!v) return;
		ui.panelWash = v;
		return () => {
			if (ui.panelWash === v) ui.panelWash = null;
		};
	});
}

/** Open the "Add to playlist" sheet for `tracks`. */
export const addToPlaylist = (tracks: Track[]) => void (ui.addTo = tracks.length ? tracks : null);
/** Open the sound quality sheet. */
export const openQuality = () => void (ui.qualityOpen = true);

/** Desktop shell from this width (the app's Breakpoints.desktop). */
export const DESKTOP_MIN = 900;
export const WIDE_MIN = 1280;
/** Phone landscape layouts (the stage's phoneLandscape mode uses the same 500 px). */
export const PHONE_LANDSCAPE_QUERY = '(orientation: landscape) and (max-height: 499px)';

/** Open Now Playing as a shallow history entry, so Back (browser, Android) closes it. */
export function openSheet(tab?: SheetTab) {
	if (tab) ui.sheetTab = tab;
	if (page.state.sheet) return;
	pushState('', { ...page.state, sheet: true });
}

/** Close the player sheet: step back over its history entry. */
export function closeSheet() {
	if (page.state.sheet) history.back();
}
