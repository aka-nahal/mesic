// The server address typed during onboarding: trimmed, without a trailing slash, and with a
// scheme. Without one, https:// is tried first, then http:// (home servers on a LAN).

/** Addresses to try in order; empty when the input can't be a server address. */
export function serverCandidates(input: string): string[] {
	const s = input.trim().replace(/\/+$/, '');
	if (!s || /\s/.test(s)) return [];
	const scheme = s.match(/^([a-z][a-z0-9+.-]*):\/\//i)?.[1]?.toLowerCase();
	if (scheme) return (scheme === 'http' || scheme === 'https') && valid(s) ? [s] : [];
	if (/^[a-z][a-z0-9+.-]*:(?!\d)/i.test(s)) return []; // mailto:, javascript: …
	const both = [`https://${s}`, `http://${s}`];
	return valid(both[0]) ? both : [];
}

function valid(u: string): boolean {
	try {
		const url = new URL(u);
		return !!url.hostname && !url.username && !url.password && !url.search && !url.hash;
	} catch {
		return false;
	}
}

/** Host (and port) for display, e.g. "music.example.com". */
export function hostOf(server: string): string {
	try {
		return new URL(server).host || server;
	} catch {
		return server;
	}
}

export type Probe = (url: string) => Promise<'ok' | 'unreachable' | 'invalid'>;
export type Resolved = { ok: true; url: string } | { ok: false; reason: 'invalid' | 'unreachable' };

/** The first candidate address that answers (https before http when no scheme was typed). */
export async function resolveServer(input: string, probe: Probe): Promise<Resolved> {
	const urls = serverCandidates(input);
	if (!urls.length) return { ok: false, reason: 'invalid' };
	let reason: 'invalid' | 'unreachable' = 'unreachable';
	for (const url of urls) {
		const r = await probe(url);
		if (r === 'ok') return { ok: true, url };
		if (r === 'invalid') reason = 'invalid';
	}
	return { ok: false, reason };
}
