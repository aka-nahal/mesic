// The signed-in user, shared by the shell (sidebar account row, avatar buttons) and the pages.
// The layout fills it from GET /me; null while signed out.
import type { User } from './types';

export const session = $state({
	user: null as User | null,
	/** This server's origin (the account row shows its host). */
	server: '',
	/** `tier=original` streams are allowed here. */
	allowOriginal: false
});

/** "music.example.com" of the server URL. */
export const hostOf = (server: string) => {
	try {
		return new URL(server).host;
	} catch {
		return server;
	}
};
