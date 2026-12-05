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

const TINTS = ['bg-tint text-sea', 'bg-peach text-ink', 'bg-mist text-pink-text', 'bg-peach-2 text-sea', 'bg-primary text-white'];
/** A stable pink-family tint per person for their initial circle. */
export function tintFor(name: string): string {
	let h = 0;
	for (const c of name) h = (h * 31 + c.charCodeAt(0)) >>> 0;
	return TINTS[h % TINTS.length];
}
