import { afterEach, describe, expect, it, vi } from 'vitest';
import { ApiError } from '../apierror';
import { apiPath, onUnauthorized, webBytes, webCall, webUpload } from './http';

const fetchMock = vi.fn();
vi.stubGlobal('fetch', fetchMock);
const reply = (status: number, body = '') => new Response(body || null, { status });
const failure = (p: Promise<unknown>) => p.then(() => Promise.reject(new Error('resolved')), (x: ApiError) => x);

afterEach(() => fetchMock.mockReset());

describe('web api calls', () => {
	it('calls the same-origin /api/v1 with the session cookie and JSON bodies', async () => {
		fetchMock.mockResolvedValueOnce(reply(200, '[{"id":1}]'));
		expect(await webCall('GET', 'albums?sort=name')).toEqual([{ id: 1 }]);
		const [url, init] = fetchMock.mock.calls[0];
		expect(url).toBe('/api/v1/albums?sort=name');
		expect(init).toMatchObject({ method: 'GET', credentials: 'same-origin' });
		expect(init.body).toBeUndefined();

		fetchMock.mockResolvedValueOnce(reply(204));
		expect(await webCall('POST', '/plays', { track_id: 3 })).toBeNull();
		const [, post] = fetchMock.mock.calls[1];
		expect(post.headers).toEqual({ 'Content-Type': 'application/json' });
		expect(JSON.parse(post.body)).toEqual({ track_id: 3 });
	});

	it('turns error answers into ApiError like the app does', async () => {
		fetchMock.mockResolvedValueOnce(reply(404, '{"error":"not found"}'));
		const e = await failure(webCall('GET', 'albums/9'));
		expect(e).toBeInstanceOf(ApiError);
		expect([e.status, e.code, e.message]).toEqual([404, 'not_found', 'not found']);
		fetchMock.mockResolvedValueOnce(reply(500, 'x'.repeat(400)));
		expect((await failure(webCall('GET', 'home'))).message).toBe('Server returned 500');
		fetchMock.mockRejectedValueOnce(new TypeError('Failed to fetch'));
		const n = await failure(webCall('GET', 'home'));
		expect([n.status, n.code]).toEqual([null, 'network']);
	});

	it('reports an ended session, but not failed logins or the session probe', async () => {
		const seen = vi.fn();
		onUnauthorized(seen);
		fetchMock.mockResolvedValue(reply(401, '{"error":"unauthorized"}'));
		await webCall('POST', 'auth/web-login', {}).catch(() => {});
		await webCall('GET', 'me').catch(() => {});
		expect(seen).not.toHaveBeenCalled();
		await webBytes('playlists/1/cover').catch(() => {});
		expect(seen).toHaveBeenCalledTimes(1);
	});

	it('only builds relative API paths', () => {
		expect(apiPath('/tracks/1/like')).toBe('/api/v1/tracks/1/like');
		for (const bad of ['', 'https://evil.test/x', '../admin', 'a/../../admin', 'a/b?..']) expect(() => apiPath(bad)).toThrow(ApiError);
	});

	it('uploads multipart forms without a JSON content type', async () => {
		fetchMock.mockResolvedValueOnce(reply(200, '{"ok":true}'));
		const form = new FormData();
		form.append('file', new Blob(['x'], { type: 'image/png' }), 'c.png');
		expect(await webUpload<{ ok: boolean }>('playlists/3/cover', form)).toEqual({ ok: true });
		const [url, init] = fetchMock.mock.calls.at(-1)!;
		expect([url, init.method, init.headers, init.body]).toEqual(['/api/v1/playlists/3/cover', 'POST', undefined, form]);
		fetchMock.mockResolvedValueOnce(reply(413, '{"error":"too big"}'));
		expect((await failure(webUpload('playlists/3/cover', form))).message).toBe('too big');
	});
});
