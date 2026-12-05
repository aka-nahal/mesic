// Generic /api/v1 calls for endpoints without a typed command. In the app they still go through
// Rust (src-tauri/src/rest.rs), which adds the Bearer token, so tokens never reach the webview;
// in the browser they are same-origin fetches with the httpOnly session cookie.
import { invoke } from '@tauri-apps/api/core';
import { ApiError } from './apierror';
import { BlobCache, type Lease } from './blobcache';
import { isTauri } from './platform';
import { webBytes, webCall } from './web/http';

export { ApiError };

interface RawError { status: number | null; code: string; message: string }

function toError(e: unknown): ApiError {
	if (e instanceof ApiError) return e;
	if (e && typeof e === 'object' && 'message' in e) {
		const r = e as RawError;
		return new ApiError(r.status ?? null, r.code ?? 'error', r.message);
	}
	return new ApiError(null, 'error', String(e));
}

export const isMissing = (e: unknown) => e instanceof ApiError && (e.status === 404 || e.status === 405 || e.status === 501);

type Method = 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE';

/** `method /api/v1/<path>`; `guest` uses the group guest pass instead of the account token. */
export async function rest<T>(method: Method, path: string, body?: unknown, guest = false): Promise<T> {
	if (!isTauri) return webCall<T>(method, path, body);
	try {
		return await invoke<T>('api_call', { method, path, body: body ?? null, guest });
	} catch (e) {
		throw toError(e);
	}
}

/** Like `rest`, but a missing endpoint (another server version) yields `fallback`. */
export async function restOr<T>(fallback: T, method: Method, path: string, body?: unknown): Promise<T> {
	try {
		return await rest<T>(method, path, body);
	} catch (e) {
		if (isMissing(e)) return fallback;
		throw e;
	}
}

/** Image bytes from an authenticated endpoint as a leased blob URL (null when there is none). */
const images = new BlobCache(
	(path) =>
		// "No image" (empty answer, or 404 in the browser) is cached; a failed fetch is not.
		(isTauri ? invoke<ArrayBuffer>('api_bytes', { path }) : webBytes(path).catch((e) => (e instanceof ApiError && e.status === 404 ? new ArrayBuffer(0) : Promise.reject(e))))
			.then((b) => (b.byteLength ? URL.createObjectURL(new Blob([b])) : null)),
	40
);
export const acquireImage = (path: string): Lease => images.acquire(path);
export const forgetImage = (path: string) => images.forget(path);

export const qs = (params: Record<string, string | number | boolean | null | undefined>) => {
	const s = new URLSearchParams();
	for (const [k, v] of Object.entries(params)) if (v !== null && v !== undefined && v !== '') s.set(k, String(v));
	const q = s.toString();
	return q ? `?${q}` : '';
};
