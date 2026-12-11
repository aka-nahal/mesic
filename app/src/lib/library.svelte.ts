// The signed-in user's playlists, shared by the sidebar, "Add to playlist" and the pages.
import { api } from './api';
import type { Playlist } from './types';

export const library = $state({
	playlists: [] as Playlist[],
	/** The playlists loaded at least once (an empty list then really means none). */
	loaded: false,
	/** The last load failed (the list is unknown, not empty; load() tries again). */
	failed: false,
	load,
	refreshPlaylists
});

let inflight: Promise<void> | null = null;

/** Load unless already loaded (the layout calls this after sign-in; views call it again after a failure). */
function load(): Promise<void> {
	if (library.loaded) return Promise.resolve();
	return refreshPlaylists();
}

/** Fetch the playlists again (after creating, renaming, adding to or deleting one). */
function refreshPlaylists(): Promise<void> {
	inflight ??= api
		.playlists()
		.then((p) => {
			library.playlists = p;
			library.loaded = true;
			library.failed = false;
		})
		.catch(() => {
			library.failed = true;
		})
		.finally(() => {
			inflight = null;
		});
	return inflight;
}
