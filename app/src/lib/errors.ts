// Plain-language text for errors shown on the sign-in screen. Calls throw ApiError
// (`{ status, code, message }`); plain strings such as "server returned 401: …" or
// "network: …" are understood too.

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

export const MESSAGES = {
	auth: 'Wrong username or password',
	network: "Can't reach that server. Check the address and that it's running.",
	url: "That doesn't look like a server address",
	rate: 'Too many tries, wait a minute',
	generic: 'Something went wrong. Try again.'
} as const;

export function friendlyError(e: unknown): FriendlyError {
	const p = parts(e);
	const status = p.status ?? statusIn(p.message);
	const m = p.message;
	const code = p.code.toLowerCase();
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
	return { title: MESSAGES.generic, details: m || null };
}
