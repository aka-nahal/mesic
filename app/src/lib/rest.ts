// Generic /api/v1 calls for endpoints without a typed command. They still go through Rust
// (src-tauri/src/rest.rs), which adds the Bearer token, so tokens never reach the webview.
import { invoke } from '@tauri-apps/api/core';

export class ApiError extends Error {
	constructor(public status: number | null, public code: string, message: string) {
		super(message);
	}
}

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

/** Image bytes from an authenticated endpoint as a blob URL (null when there is none). */
const blobs = new Map<string, Promise<string | null>>();
export function imageUrl(path: string): Promise<string | null> {
	let p = blobs.get(path);
	if (!p) {
		p = invoke<ArrayBuffer>('api_bytes', { path })
			.then((b) => (b.byteLength ? URL.createObjectURL(new Blob([b])) : null))
			.catch(() => null);
		blobs.set(path, p);
	}
	return p;
}
export const forgetImage = (path: string) => blobs.delete(path);

export const qs = (params: Record<string, string | number | boolean | null | undefined>) => {
	const s = new URLSearchParams();
	for (const [k, v] of Object.entries(params)) if (v !== null && v !== undefined && v !== '') s.set(k, String(v));
	const q = s.toString();
	return q ? `?${q}` : '';
};
