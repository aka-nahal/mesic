// Friend requests and friendships (GET /friends), for the sidebar badge, the Library chip and the
// Friends page. The web has no push: the list polls every 60 s while the tab is visible, and on
// window focus. Every action refreshes it.
import { api } from './api';
import { ApiError } from './apierror';
import type { FriendEntry, FriendRequestResult, FriendsOverview, Id } from './types';

export const POLL_MS = 60_000;

let timer: ReturnType<typeof setInterval> | undefined;
let inflight: Promise<void> | null = null;

export const friendreqs = $state({
	overview: null as FriendsOverview | null,
	/** Requests waiting on you (the badge). */
	get incoming() {
		return this.overview?.incoming ?? [];
	},
	start,
	stop,
	refresh,
	sendRequest,
	accept,
	decline,
	cancel,
	unfriend
});


function refresh(): Promise<void> {
	inflight ??= api
		.friends()
		.then((o) => {
			friendreqs.overview = o;
		})
		.catch(() => {})
		.finally(() => (inflight = null));
	return inflight;
}

function visible() {
	return typeof document === 'undefined' || document.visibilityState === 'visible';
}
function onFocus() {
	void refresh();
}
function onVisible() {
	if (visible()) void refresh();
}

/** Start polling (signed in). */
function start() {
	if (timer !== undefined) return;
	void refresh();
	timer = setInterval(() => visible() && void refresh(), POLL_MS);
	if (typeof window !== 'undefined') {
		window.addEventListener('focus', onFocus);
		document.addEventListener('visibilitychange', onVisible);
	}
}

/** Stop polling (signed out). */
function stop() {
	clearInterval(timer);
	timer = undefined;
	friendreqs.overview = null;
	if (typeof window !== 'undefined') {
		window.removeEventListener('focus', onFocus);
		document.removeEventListener('visibilitychange', onVisible);
	}
}

async function after<T>(p: () => Promise<T>): Promise<T> {
	try {
		return await p();
	} finally {
		await refresh();
	}
}

/** Send a request by username: `pending`, or `accepted` when they had asked you already. */
function sendRequest(username: string): Promise<FriendRequestResult> {
	return after(() => api.sendFriendRequest(username.trim()));
}
function accept(userId: Id) {
	return after(() => api.acceptFriend(userId));
}
function decline(userId: Id) {
	return after(() => api.declineFriend(userId));
}
/** Withdraw a request you sent. */
function cancel(userId: Id) {
	return after(() => api.cancelFriendRequest(userId));
}
function unfriend(userId: Id) {
	return after(() => api.unfriend(userId));
}

/** Already a friend (by username, any case), from the last overview. */
export function alreadyFriends(o: FriendsOverview | null, username: string): FriendEntry | null {
	const u = username.trim().toLowerCase();
	return o?.friends.find((f) => f.username.toLowerCase() === u) ?? null;
}

/**
 * Toast after sending a request. The server answers `accepted` both when they had asked you (a new
 * friendship) and when you were friends already, so `before` (the overview from before sending)
 * tells the two apart.
 */
export function requestSentText(before: FriendsOverview | null, r: FriendRequestResult): string {
	const name = r.user.username;
	if (r.status === 'accepted') return before?.friends.some((f) => f.user_id === r.user.user_id) ? `You and ${name} are already friends` : `You and ${name} are now friends`;
	return before?.outgoing.some((f) => f.user_id === r.user.user_id) ? `You already asked ${name}` : `Request sent to ${name}`;
}

/** Inline text for a failed request (the Add a friend form). */
export function friendRequestError(e: unknown, username: string): string {
	const status = e instanceof ApiError || (e && typeof e === 'object') ? (e as { status?: unknown }).status : null;
	const message = e instanceof Error ? e.message : '';
	if (status === 429) return 'Too many requests. Wait a minute and try again.';
	if (status === 400 && /unknown user/i.test(message)) return `No one called “${username.trim()}” on this server.`;
	if (status === 400 && /required/i.test(message)) return 'Type a username first.';
	if (message) return message;
	return 'Something went wrong. Try again.';
}

/** "99+" cap for badges. */
export const badgeCount = (n: number) => (n > 99 ? '99+' : String(n));
