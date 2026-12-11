// Same-origin /api/v1 calls for the browser web player. The session is an httpOnly cookie set by
// POST /api/v1/auth/web-login: no token is ever visible to scripts or stored in localStorage.
import { ApiError } from '../apierror';

export type Method = 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE';

const CODES: Record<number, string> = { 401: 'unauthorized', 403: 'forbidden', 404: 'not_found', 429: 'rate_limited' };

/** The server's `{ "error": ... }` answer as an ApiError. */
export async function errorFrom(res: Response): Promise<ApiError> {
	const text = await res.text().catch(() => '');
	let message = '';
	let code = '';
	try {
		const v = JSON.parse(text) as { error?: unknown; code?: unknown };
		if (typeof v?.error === 'string') message = v.error;
		if (typeof v?.code === 'string') code = v.code;
	} catch {
		/* not JSON */
	}
	if (!message) message = text.trim() && text.length <= 300 ? text.trim() : `Server returned ${res.status}`;
	return new ApiError(res.status, code || CODES[res.status] || 'http_error', message);
}

/** `/api/v1/<path>` for a relative API path (no scheme, no `..`). */
export function apiPath(path: string): string {
	const p = path.replace(/^\/+/, '');
	if (!p || p.includes('://') || p.split(/[/?]/).includes('..')) throw new ApiError(null, 'bad_path', 'Invalid API path');
	return `/api/v1/${p}`;
}

let unauthorized: () => void = () => {};
/** Called when a call outside auth/ answers 401 (the session ended): the layout goes to /login. */
export const onUnauthorized = (fn: () => void) => void (unauthorized = fn);

/** `body` is sent as JSON, or as multipart when it is FormData (the browser sets the boundary). */
export async function webFetch(method: Method, path: string, body?: unknown): Promise<Response> {
	const url = apiPath(path);
	const none = body === undefined || body === null;
	const form = typeof FormData !== 'undefined' && body instanceof FormData;
	let res: Response;
	try {
		res = await fetch(url, {
			method,
			credentials: 'same-origin',
			headers: none || form ? undefined : { 'Content-Type': 'application/json' },
			body: none ? undefined : form ? body : JSON.stringify(body)
		});
	} catch (e) {
		throw new ApiError(null, 'network', `Can't reach the server (${e instanceof Error ? e.message : e})`);
	}
	if (!res.ok) {
		const err = await errorFrom(res);
		if (res.status === 401 && !path.replace(/^\/+/, '').startsWith('auth/') && path !== 'me') unauthorized();
		throw err;
	}
	return res;
}

/** JSON answer of `method /api/v1/<path>` (null for an empty body). */
export async function webCall<T>(method: Method, path: string, body?: unknown): Promise<T> {
	const text = await (await webFetch(method, path, body)).text();
	return (text ? JSON.parse(text) : null) as T;
}

export const webBytes = async (path: string): Promise<ArrayBuffer> => (await webFetch('GET', path)).arrayBuffer();

/** Multipart upload (`POST` by default): JSON answer, null for an empty body. */
export async function webUpload<T>(path: string, form: FormData, method: Method = 'POST'): Promise<T> {
	const text = await (await webFetch(method, path, form)).text();
	return (text ? JSON.parse(text) : null) as T;
}
