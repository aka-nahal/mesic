import { afterEach, describe, expect, it, vi } from 'vitest';
import { webApi, webCoverUrl } from './api';

const fetchMock = vi.fn();
vi.stubGlobal('fetch', fetchMock);
vi.stubGlobal('location', new URL('https://music.example.com/album/3'));
const reply = (status: number, body: unknown = null) => new Response(body === null ? null : JSON.stringify(body), { status });

afterEach(() => fetchMock.mockReset());

describe('webApi', () => {
	it('reads the session from /me (null when signed out)', async () => {
		fetchMock.mockResolvedValueOnce(reply(200, { id: 1, username: 'bob', role: 'user' }));
		expect(await webApi.session()).toEqual({ server: 'https://music.example.com', user: { id: 1, username: 'bob', role: 'user' }, allowOriginal: false });
		fetchMock.mockResolvedValueOnce(reply(200, { id: 1, username: 'bob', role: 'user', allow_original: true }));
		expect((await webApi.session())?.allowOriginal).toBe(true);
		fetchMock.mockResolvedValueOnce(reply(401, { error: 'unauthorized' }));
		expect(await webApi.session()).toBeNull();
	});

	it('logs in with username and password only, and explains refusals', async () => {
		fetchMock.mockResolvedValueOnce(reply(200, { id: 1, username: 'bob', role: 'user' }));
		await webApi.login('ignored', 'bob', 'pw');
		const [url, init] = fetchMock.mock.calls[0];
		expect(url).toBe('/api/v1/auth/web-login');
		expect(JSON.parse(init.body)).toEqual({ username: 'bob', password: 'pw' });
		fetchMock.mockResolvedValueOnce(reply(401, { error: 'unauthorized' }));
		expect((await webApi.login('', 'bob', 'x').catch((e) => e)).message).toBe('Wrong username or password.');
		fetchMock.mockResolvedValueOnce(reply(429, { error: 'too many requests' }));
		expect((await webApi.login('', 'bob', 'x').catch((e) => e)).message).toMatch(/Too many attempts/);
	});

	it('maps the app commands onto /api/v1', async () => {
		fetchMock.mockResolvedValue(reply(204));
		await webApi.setLiked(5, true);
		await webApi.setLiked(5, false);
		await webApi.playlistAdd(2, [7, 8]);
		await webApi.reportPlay({ track_id: 7, listened_ms: 31000, skipped: false, played_at: 1 });
		await webApi.search('a b&c');
		const calls = fetchMock.mock.calls.map(([u, i]) => `${i.method} ${u}`);
		expect(calls).toEqual(['PUT /api/v1/tracks/5/like', 'DELETE /api/v1/tracks/5/like', 'POST /api/v1/playlists/2/tracks', 'POST /api/v1/plays', 'GET /api/v1/search?q=a%20b%26c']);
		expect(JSON.parse(fetchMock.mock.calls[2][1].body)).toEqual({ track_ids: [7, 8], position: null });
	});

	it('returns absolute stream URLs and plain cover URLs', async () => {
		fetchMock.mockResolvedValueOnce(reply(200, { url: '/api/v1/stream/7?tier=high&exp=1&sig=ab', expires_at: 1 }));
		expect((await webApi.streamUrl(7, 'high')).url).toBe('https://music.example.com/api/v1/stream/7?tier=high&exp=1&sig=ab');
		expect(fetchMock.mock.calls[0][0]).toBe('/api/v1/tracks/7/stream-url?tier=high');
		expect(webCoverUrl('ab/c', 300)).toBe('/api/v1/covers/ab%2Fc?size=300');
	});

	it('maps friend requests and playlist details', async () => {
		fetchMock.mockResolvedValue(reply(204));
		await webApi.sendFriendRequest('ana');
		await webApi.acceptFriend(4);
		await webApi.declineFriend(4);
		await webApi.cancelFriendRequest(5);
		await webApi.unfriend(6);
		await webApi.updatePlaylist(2, { description: '' });
		await webApi.removePlaylistCover(2);
		await webApi.createPlaylist('Night', 'Slow songs');
		const calls = fetchMock.mock.calls.map(([u, i]) => `${i.method} ${u}`);
		expect(calls).toEqual([
			'POST /api/v1/friends/requests',
			'POST /api/v1/friends/requests/4/accept',
			'POST /api/v1/friends/requests/4/decline',
			'DELETE /api/v1/friends/requests/5',
			'DELETE /api/v1/friends/6',
			'PATCH /api/v1/playlists/2',
			'DELETE /api/v1/playlists/2/cover',
			'POST /api/v1/playlists'
		]);
		expect(JSON.parse(fetchMock.mock.calls[0][1].body)).toEqual({ username: 'ana' });
		expect(JSON.parse(fetchMock.mock.calls[5][1].body)).toEqual({ description: '' });
		expect(JSON.parse(fetchMock.mock.calls[7][1].body)).toEqual({ name: 'Night', description: 'Slow songs' });
	});
});
