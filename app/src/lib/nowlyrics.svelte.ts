// Lyrics of the playing song, fetched once per song and shared (player bar, Now Playing, stage).
import { api } from './api';
import { playback } from './playback.svelte';
import { isMissing } from './rest';
import type { Id, Lyrics } from './types';

const cache = new Map<Id, Lyrics | null>();
const state = $state({ id: 0 as Id, lyrics: null as Lyrics | null, loaded: false });

let inflight: Id | null = null;
function ensure(id: Id) {
	if (state.id === id && state.loaded) return;
	if (cache.has(id)) {
		Object.assign(state, { id, lyrics: cache.get(id) ?? null, loaded: true });
		return;
	}
	Object.assign(state, { id, lyrics: null, loaded: false });
	if (inflight === id) return;
	inflight = id;
	api.lyrics(id)
		.then((l) => (l && l.lines?.length ? l : null))
		.then(
			(l) => {
				cache.set(id, l);
				if (cache.size > 50) cache.delete(cache.keys().next().value!);
				return l;
			},
			// Only "not found" means no lyrics; a failed request is not remembered, so the song
			// asks again the next time it comes up.
			(e) => {
				if (isMissing(e)) cache.set(id, null);
				return null;
			}
		)
		.then((l) => {
			if (inflight === id) inflight = null;
			if (state.id === id) Object.assign(state, { lyrics: l, loaded: true });
		});
}

/** The playing song's lyrics (null: none, or not loaded yet; see `loaded`). Read it in a reactive context. */
export const nowLyrics = {
	get lyrics(): Lyrics | null {
		const id = playback.current?.id;
		if (!id) return null;
		queueMicrotask(() => ensure(id));
		return state.id === id ? state.lyrics : null;
	},
	get loaded(): boolean {
		const id = playback.current?.id;
		return !!id && state.id === id && state.loaded;
	}
};
