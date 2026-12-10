// Typed server calls of the web player: same-origin /api/v1 fetches with the httpOnly session
// cookie (see web/api.ts).
import type { Lease } from './blobcache';
import { webApi, webCoverUrl } from './web/api';

export const api = webApi;

const noop = () => {};

/** Cover art URL (covers are public, so `<img>` loads them directly). Release it when done. */
export function acquireCover(coverId: string | null | undefined, size = 300): Lease | null {
	if (!coverId) return null;
	return { url: Promise.resolve(webCoverUrl(coverId, size)), release: noop };
}

export const fmtTime = (ms: number | null | undefined) => {
	if (!Number.isFinite(ms)) return '–:––';
	const s = Math.max(0, Math.floor((ms as number) / 1000));
	return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
};
