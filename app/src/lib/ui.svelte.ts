// App-wide sheets opened from anywhere (track/album/playlist menus) and the player sheet.
import { pushState } from '$app/navigation';
import { page } from '$app/state';
import type { GroupMode, Id } from './types';

export type SheetTab = 'art' | 'lyrics' | 'queue';

export const ui = $state({
	/** "Start group session" sheet with the tracks to start with. */
	startGroup: null as null | { trackIds: Id[]; title: string; mode?: GroupMode },
	devicePicker: false,
	/** What the player sheet shows in its stage (narrow) or side panel (wide, never 'art'). */
	sheetTab: 'art' as SheetTab,
	/** Pixels the mini player has been dragged up while opening the sheet; null when not dragging. */
	sheetPeek: null as number | null,
	/** Wide layout (1024px and up, 900px in the desktop app): sidebar, bottom player bar, two-column sheet. */
	wide: false
});

/** Open the player sheet as a shallow history entry, so Back (browser, Android) closes it. */
export function openSheet(tab?: SheetTab) {
	if (tab) ui.sheetTab = tab;
	if (page.state.sheet) return;
	pushState('', { ...page.state, sheet: true });
}

/** Close the player sheet: step back over its history entry. */
export function closeSheet() {
	if (page.state.sheet) history.back();
}
