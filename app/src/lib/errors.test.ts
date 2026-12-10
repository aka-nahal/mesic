import { describe, expect, it } from 'vitest';
import { ApiError } from './apierror';
import { MESSAGES, friendlyError } from './errors';
import { hostOf } from './serverurl';

describe('friendlyError', () => {
	it('maps wrong credentials (message strings and ApiError)', () => {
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
	it('falls back to a generic sentence with the details', () => {
		const f = friendlyError('server returned 500: database is locked');
		expect(f.title).toBe(MESSAGES.generic);
		expect(f.details).toBe('server returned 500: database is locked');
		expect(friendlyError(undefined).title).toBe(MESSAGES.generic);
	});
});

describe('hostOf', () => {
	it('shows the host', () => {
		expect(hostOf('https://music.example.com:8443/x')).toBe('music.example.com:8443');
		expect(hostOf('not a url')).toBe('not a url');
	});
});
