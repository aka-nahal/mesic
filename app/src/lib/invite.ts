// Group invites and other links into the app: `mesic://join/<code>`, `<server>/join/<code>`
// share links, a bare 6-char code, and the Last.fm callback (`mesic://lastfm?token=`).

export interface Invite { code: string; server: string | null }

const CODE = /^[A-Za-z0-9]{6}$/;

export function parseInvite(input: string): Invite | null {
	const s = input.trim();
	if (CODE.test(s)) return { code: s.toUpperCase(), server: null };
	const m = s.match(/^mesic:\/\/join\/([A-Za-z0-9]{6})\/?(?:\?(.*))?$/i);
	if (m) {
		const server = new URLSearchParams(m[2] ?? '').get('server');
		return { code: m[1].toUpperCase(), server: server && /^https?:\/\//.test(server) ? server.replace(/\/+$/, '') : null };
	}
	try {
		const u = new URL(s);
		if (u.protocol !== 'http:' && u.protocol !== 'https:') return null;
		const j = u.pathname.match(/^(.*)\/join\/([A-Za-z0-9]{6})\/?$/);
		if (!j) return null;
		return { code: j[2].toUpperCase(), server: `${u.origin}${j[1]}` };
	} catch {
		return null;
	}
}

/** App route for an opened link (null when it isn't ours). */
export function routeFor(url: string): string | null {
	const inv = parseInvite(url);
	if (inv) return `/join/${inv.code}${inv.server ? `?server=${encodeURIComponent(inv.server)}` : ''}`;
	const lf = url.match(/^mesic:\/\/lastfm\/?\?(.*)$/i);
	if (lf) {
		const token = new URLSearchParams(lf[1]).get('token');
		return token ? `/settings?lastfm_token=${encodeURIComponent(token)}` : null;
	}
	return null;
}

/** App link for a QR code: opens Mesic directly and carries the server for guests. */
export function appLink(code: string, shareUrl: string): string {
	const inv = parseInvite(shareUrl);
	return `mesic://join/${code}${inv?.server ? `?server=${encodeURIComponent(inv.server)}` : ''}`;
}
