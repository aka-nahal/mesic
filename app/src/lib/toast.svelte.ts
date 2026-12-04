// Short messages at the bottom of the screen (server refusals, "Link copied"...).
import { ApiError } from './rest';

export interface Toast { id: number; text: string; kind: 'info' | 'error' }
export const toasts = $state<Toast[]>([]);
let seq = 0;

export function toast(text: string, kind: Toast['kind'] = 'info', ms = 3500) {
	const id = ++seq;
	toasts.push({ id, text, kind });
	setTimeout(() => {
		const i = toasts.findIndex((t) => t.id === id);
		if (i >= 0) toasts.splice(i, 1);
	}, ms);
}

/** Friendlier text for server error codes (the server's own message otherwise). */
const CODES: Record<string, string> = {
	session_full: 'Session is full',
	session_locked: 'The host locked this session',
	rate_limited: 'Slow down a little',
	guest_join_disabled: 'Guest join is turned off on this server',
	banned: 'You were removed from this session',
	not_found: 'Not found',
	device_not_found: 'That device is offline',
	queue_limit: '',
	queue_full: 'The queue is full'
};

export function errorText(e: unknown): string {
	if (e instanceof ApiError) return (CODES[e.code] || e.message || 'Something went wrong').trim();
	if (e && typeof e === 'object' && 'code' in e && 'message' in e) {
		const x = e as { code: string; message: string };
		return CODES[x.code] || x.message;
	}
	return String(e instanceof Error ? e.message : e);
}

export const toastError = (e: unknown) => toast(errorText(e), 'error');
