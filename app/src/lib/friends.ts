// Friend activity helpers (Home card and the Friends page). A "friend" is any other user on the
// server who turned on "Share what I'm playing"; there is no follow list.
import { ApiError } from './apierror';

/** The server refuses friend activity (403) while your own sharing is off. */
export const sharingOff = (e: unknown) => (e instanceof ApiError || (!!e && typeof e === 'object')) && (e as { status?: unknown }).status === 403;

export function timeAgo(at: number, now = Date.now() / 1000): string {
	const m = Math.max(0, Math.round((now - at) / 60));
	if (m < 1) return 'just now';
	if (m < 60) return `${m} min ago`;
	const h = Math.round(m / 60);
	if (h < 24) return `${h} h ago`;
	const d = Math.round(h / 24);
	return d === 1 ? 'yesterday' : `${d} days ago`;
}

/** Avatar tones (Avatar.svelte): background and a readable initial on it, in both themes. */
export const AVATAR_TONES = [
	'bg-accent-soft text-accent-strong',
	'bg-violet/20 text-fg',
	'bg-peach/25 text-fg',
	'bg-lime/18 text-fg',
	'bg-high text-fg'
] as const;

/** A stable hash of a name (same person, same tone). */
export function nameHash(name: string): number {
	let h = 0;
	for (const c of name) h = (h * 31 + c.charCodeAt(0)) >>> 0;
	return h;
}

/** A stable tone per person for their initial circle (classes from AVATAR_TONES). */
export function tintFor(name: string): string {
	return AVATAR_TONES[nameHash(name) % AVATAR_TONES.length];
}

/** "Friends since March 2026". */
export function sinceLabel(at: number): string {
	return new Date(at * 1000).toLocaleDateString('en-GB', { month: 'long', year: 'numeric' });
}
