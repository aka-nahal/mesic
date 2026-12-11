import { afterEach, describe, expect, it, vi } from 'vitest';
import { ApiError } from './apierror';
import type { FriendsOverview } from './types';

let overview: FriendsOverview = { friends: [], incoming: [], outgoing: [] };
const api = {
	friends: vi.fn(async () => overview),
	sendFriendRequest: vi.fn(async (username: string) => ({ status: 'pending', user: { user_id: 2, username, since: 1 } })),
	acceptFriend: vi.fn(async () => {}),
	declineFriend: vi.fn(async () => {}),
	cancelFriendRequest: vi.fn(async () => {}),
	unfriend: vi.fn(async () => {})
};
vi.mock('./api', () => ({ api }));
const { alreadyFriends, badgeCount, friendRequestError, friendreqs, POLL_MS, requestSentText } = await import('./friendreqs.svelte');

afterEach(() => {
	friendreqs.stop();
	vi.useRealTimers();
	vi.clearAllMocks();
});

describe('friend requests', () => {
	it('loads the overview and polls while started', async () => {
		vi.useFakeTimers();
		overview = { friends: [], incoming: [{ user_id: 3, username: 'ana', since: 5 }], outgoing: [] };
		friendreqs.start();
		await vi.waitFor(() => expect(friendreqs.incoming.length).toBe(1));
		expect(api.friends).toHaveBeenCalledTimes(1);
		await vi.advanceTimersByTimeAsync(POLL_MS);
		expect(api.friends).toHaveBeenCalledTimes(2);
		friendreqs.stop();
		await vi.advanceTimersByTimeAsync(POLL_MS * 2);
		expect(api.friends).toHaveBeenCalledTimes(2);
		expect(friendreqs.incoming).toEqual([]);
	});

	it('refreshes after every action, even a failed one', async () => {
		await friendreqs.sendRequest('  bob ');
		expect(api.sendFriendRequest).toHaveBeenCalledWith('bob');
		await friendreqs.accept(3);
		await friendreqs.decline(4);
		await friendreqs.cancel(5);
		await friendreqs.unfriend(6);
		expect(api.friends).toHaveBeenCalledTimes(5);
		api.acceptFriend.mockRejectedValueOnce(new ApiError(404, 'not_found', 'not found'));
		await expect(friendreqs.accept(9)).rejects.toThrow();
		expect(api.friends).toHaveBeenCalledTimes(6);
	});

	it('words the failures', () => {
		expect(friendRequestError(new ApiError(400, 'http_error', 'unknown user'), ' zed ')).toBe('No one called “zed” on this server.');
		expect(friendRequestError(new ApiError(429, 'rate_limited', 'x'), 'a')).toBe('Too many requests. Wait a minute and try again.');
		expect(friendRequestError(new ApiError(400, 'http_error', 'You are already friends'), 'a')).toBe('You are already friends');
		expect(friendRequestError(null, 'a')).toBe('Something went wrong. Try again.');
		expect([badgeCount(3), badgeCount(120)]).toEqual(['3', '99+']);
	});

	it('tells an existing friendship apart from a new one', () => {
		const robin = { user_id: 4, username: 'robin', since: 9 };
		const before: FriendsOverview = { friends: [robin], incoming: [], outgoing: [{ user_id: 5, username: 'sam', since: 1 }] };
		expect(alreadyFriends(before, ' Robin ')).toEqual(robin);
		expect(alreadyFriends(before, 'sam')).toBeNull();
		expect(alreadyFriends(null, 'robin')).toBeNull();
		expect(requestSentText(before, { status: 'accepted', user: robin })).toBe('You and robin are already friends');
		expect(requestSentText(before, { status: 'accepted', user: { user_id: 6, username: 'ana', since: 9 } })).toBe('You and ana are now friends');
		expect(requestSentText(before, { status: 'pending', user: { user_id: 5, username: 'sam', since: 1 } })).toBe('You already asked sam');
		expect(requestSentText(null, { status: 'pending', user: { user_id: 7, username: 'kai', since: 1 } })).toBe('Request sent to kai');
	});
});
