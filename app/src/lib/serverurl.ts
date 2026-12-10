/** Host (and port) of a server address for display, e.g. "music.example.com". */
export function hostOf(server: string): string {
	try {
		return new URL(server).host || server;
	} catch {
		return server;
	}
}
