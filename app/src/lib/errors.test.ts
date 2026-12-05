import { describe, expect, it } from 'vitest';
import { ApiError } from './apierror';
import { MESSAGES, friendlyError } from './errors';
import { hostOf, resolveServer, serverCandidates } from './serverurl';

describe('friendlyError', () => {
	it('maps wrong credentials (app strings and web ApiError)', () => {
		expect(friendlyError('server returned 401: {"error":"invalid credentials"}').title).toBe(MESSAGES.auth);
		expect(friendlyError(new ApiError(401, 'unauthorized', 'Wrong username or password.')).title).toBe(MESSAGES.auth);
		expect(friendlyError({ status: 401, code: 'unauthorized', message: 'x' }).details).toBeNull();
	});
	it('maps unreachable servers', () => {
		const f = friendlyError('network: error sending request for url (https://nope.example/api/v1/auth/login)');
		expect(f.title).toBe(MESSAGES.network);
		expect(f.details).toContain('error sending request');
		expect(friendlyError(new ApiError(null, 'network', "Can't reach the server (Failed to fetch)")).title).toBe(MESSAGES.network);
		expect(friendlyError(new TypeError('Failed to fetch')).title).toBe(MESSAGES.network);
	});
	it('maps bad addresses', () => {
		expect(friendlyError('invalid server url: relative URL without a base').title).toBe(MESSAGES.url);
		expect(friendlyError({ status: null, code: 'bad_server', message: 'Server URL must start with http:// or https://' }).title).toBe(MESSAGES.url);
	});
	it('maps rate limits', () => {
		expect(friendlyError('server returned 429: Too many requests').title).toBe(MESSAGES.rate);
		expect(friendlyError(new ApiError(429, 'rate_limited', 'Too many attempts.')).title).toBe(MESSAGES.rate);
	});
	it('keeps group refusals and an optional not-found text', () => {
		expect(friendlyError({ status: 409, code: 'session_full', message: 'full' }).title).toBe('That session is full');
		expect(friendlyError(new ApiError(404, 'not_found', 'Not found'), { notFound: 'No session with this code' }).title).toBe('No session with this code');
	});
	it('falls back to a generic sentence with the details', () => {
		const f = friendlyError('server returned 500: database is locked');
		expect(f.title).toBe(MESSAGES.generic);
		expect(f.details).toBe('server returned 500: database is locked');
		expect(friendlyError(undefined).title).toBe(MESSAGES.generic);
	});
});

describe('serverCandidates', () => {
	it('trims, strips trailing slashes and keeps an explicit scheme', () => {
		expect(serverCandidates('  https://music.example.com/// ')).toEqual(['https://music.example.com']);
		expect(serverCandidates('http://192.168.1.5:8080/mesic/')).toEqual(['http://192.168.1.5:8080/mesic']);
	});
	it('tries https then http without a scheme', () => {
		expect(serverCandidates('music.local:4533')).toEqual(['https://music.local:4533', 'http://music.local:4533']);
		expect(serverCandidates('localhost')).toEqual(['https://localhost', 'http://localhost']);
	});
	it('rejects things that are not server addresses', () => {
		for (const bad of ['', '   ', 'ftp://x.y', 'mailto:a@b.c', 'javascript:alert(1)', 'two words', 'https://']) expect(serverCandidates(bad)).toEqual([]);
	});
	it('shows the host', () => {
		expect(hostOf('https://music.example.com:8443/x')).toBe('music.example.com:8443');
		expect(hostOf('not a url')).toBe('not a url');
	});
});

describe('resolveServer', () => {
	it('falls back from https to http', async () => {
		const tried: string[] = [];
		const r = await resolveServer('nas.local:4533/', async (u) => (tried.push(u), u.startsWith('http://') ? 'ok' : 'unreachable'));
		expect(r).toEqual({ ok: true, url: 'http://nas.local:4533' });
		expect(tried).toEqual(['https://nas.local:4533', 'http://nas.local:4533']);
	});
	it('stops at the first answer and reports failures', async () => {
		expect(await resolveServer('music.example.com', async () => 'ok')).toEqual({ ok: true, url: 'https://music.example.com' });
		expect(await resolveServer('music.example.com', async () => 'unreachable')).toEqual({ ok: false, reason: 'unreachable' });
		expect(await resolveServer('ftp://x', async () => 'ok')).toEqual({ ok: false, reason: 'invalid' });
	});
});
