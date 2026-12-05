// Plain-language text for errors shown during onboarding (sign in, server address, guest join).
// The app's Rust side rejects with strings like "server returned 401: …", "network: …" or
// "invalid server url: …", or with `{ status, code, message }`; the web player throws ApiError.

export interface FriendlyError {
	/** Short sentence for the user. */
	title: string;
	/** The raw error, for a collapsed "Details" (null when the title says it all). */
	details: string | null;
}

interface Parts { status: number | null; code: string; message: string }

function parts(e: unknown): Parts {
	if (e && typeof e === 'object') {
		const o = e as { status?: unknown; code?: unknown; message?: unknown };
		const message = typeof o.message === 'string' ? o.message : String(e);
		return { status: typeof o.status === 'number' ? o.status : null, code: typeof o.code === 'string' ? o.code : '', message };
	}
	return { status: null, code: '', message: typeof e === 'string' ? e : String(e ?? '') };
}

/** HTTP status inside a message such as "server returned 401: {…}". */
const statusIn = (m: string) => Number(m.match(/\breturned (\d{3})\b/i)?.[1] ?? m.match(/^HTTP (\d{3})\b/)?.[1] ?? 0) || null;

/** Group session refusals that already read well. */
const GROUP: Record<string, string> = {
	session_full: 'That session is full',
	session_locked: 'The host locked this session',
	guest_join_disabled: "This server doesn't allow guests",
	banned: 'You were removed from this session'
};

export const MESSAGES = {
	auth: 'Wrong username or password',
	network: "Can't reach that server. Check the address and that it's running.",
	url: "That doesn't look like a server address",
	rate: 'Too many tries, wait a minute',
	generic: 'Something went wrong. Try again.'
} as const;

export function friendlyError(e: unknown, opts: { notFound?: string } = {}): FriendlyError {
	const p = parts(e);
	const status = p.status ?? statusIn(p.message);
	const m = p.message;
	const code = p.code.toLowerCase();
	if (GROUP[code]) return { title: GROUP[code], details: null };
	if (status === 401 || code === 'unauthorized' || /\bunauthori[sz]ed\b|wrong username or password|invalid credentials/i.test(m))
		return { title: MESSAGES.auth, details: null };
	if (status === 429 || code === 'rate_limited' || /too many (requests|attempts|tries)|rate.?limit/i.test(m)) return { title: MESSAGES.rate, details: null };
	if (code === 'bad_server' || code === 'bad_url' || /invalid server url|relative url without a base|must start with http|invalid (domain|ipv[46]|port)|empty host|invalid url/i.test(m))
		return { title: MESSAGES.url, details: m || null };
	if (
		code === 'network' ||
		(status === null && /^network\b|error sending request|connection (refused|reset|closed)|dns|timed? ?out|unreachable|failed to fetch|networkerror|load failed|can't reach/i.test(m))
	)
		return { title: MESSAGES.network, details: m || null };
	if (status === 404 && opts.notFound) return { title: opts.notFound, details: null };
	return { title: MESSAGES.generic, details: m || null };
}
