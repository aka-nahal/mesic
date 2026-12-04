// App-wide sheets opened from anywhere (track/album/playlist menus).
import type { Id } from './types';

export const ui = $state({
	/** "Start group session" sheet with the tracks to start with. */
	startGroup: null as null | { trackIds: Id[]; title: string },
	devicePicker: false
});
