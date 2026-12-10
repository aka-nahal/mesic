// Generic /api/v1 calls for endpoints without a typed call in api.ts: same-origin fetches with
// the httpOnly session cookie.
import { ApiError } from './apierror';
import { BlobCache, type Lease } from './blobcache';
import { webBytes, webCall } from './web/http';

export { ApiError };

export const isMissing = (e: unknown) => e instanceof ApiError && (e.status === 404 || e.status === 405 || e.status === 501);

type Method = 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE';

/** `method /api/v1/<path>`. */
export const rest = <T>(method: Method, path: string, body?: unknown): Promise<T> => webCall<T>(method, path, body);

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
		// "No image" (empty answer or 404) is cached; a failed fetch is not.
		webBytes(path)
			.catch((e) => (e instanceof ApiError && e.status === 404 ? new ArrayBuffer(0) : Promise.reject(e)))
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
