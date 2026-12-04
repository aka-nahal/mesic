import { describe, expect, it } from 'vitest';
import { appLink, parseInvite, routeFor } from './invite';

describe('invites', () => {
	it('parses codes, deep links and share links', () => {
		expect(parseInvite(' abc123 ')).toEqual({ code: 'ABC123', server: null });
		expect(parseInvite('mesic://join/k7m2pq')).toEqual({ code: 'K7M2PQ', server: null });
		expect(parseInvite('https://music.example.com/join/K7M2PQ')).toEqual({ code: 'K7M2PQ', server: 'https://music.example.com' });
		expect(parseInvite('http://10.0.0.2:8080/mesic/join/K7M2PQ/')).toEqual({ code: 'K7M2PQ', server: 'http://10.0.0.2:8080/mesic' });
		expect(parseInvite('https://x/join/TOOLONG1')).toBeNull();
		expect(parseInvite('ftp://x/join/K7M2PQ')).toBeNull();
		expect(parseInvite('hello')).toBeNull();
		expect(parseInvite('mesic://join/K7M2PQ?server=https%3A%2F%2Fh%2Fm%2F')).toEqual({ code: 'K7M2PQ', server: 'https://h/m' });
		expect(parseInvite('mesic://join/K7M2PQ?server=javascript%3Ax')).toEqual({ code: 'K7M2PQ', server: null });
		expect(appLink('K7M2PQ', 'https://h/m/join/K7M2PQ')).toBe('mesic://join/K7M2PQ?server=https%3A%2F%2Fh%2Fm');
		expect(routeFor(appLink('K7M2PQ', 'https://h/join/K7M2PQ'))).toBe('/join/K7M2PQ?server=https%3A%2F%2Fh');
	});
	it('routes links', () => {
		expect(routeFor('mesic://join/K7M2PQ')).toBe('/join/K7M2PQ');
		expect(routeFor('https://h/join/K7M2PQ')).toBe('/join/K7M2PQ?server=https%3A%2F%2Fh');
		expect(routeFor('mesic://lastfm?token=t0k')).toBe('/settings?lastfm_token=t0k');
		expect(routeFor('mesic://other')).toBeNull();
	});
});
