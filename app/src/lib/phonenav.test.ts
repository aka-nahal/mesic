import { describe, expect, it } from 'vitest';
import { activeTab, hasBack, tabOf } from './phonenav';

describe('phone navigation', () => {
	it('lights the tab a page belongs to, else the one it came from', () => {
		expect(tabOf('/')).toBe('/');
		expect(tabOf('/search')).toBe('/search');
		expect(tabOf('/library')).toBe('/library');
		for (const p of ['/friends', '/history', '/wrapped']) expect(activeTab(p, '/')).toBe('/library');
		for (const p of ['/album/3', '/artist/2', '/playlist/1', '/mix/daily-1', '/queue', '/settings']) {
			expect(tabOf(p)).toBeNull();
			expect(activeTab(p, '/search')).toBe('/search');
		}
		expect(tabOf('/searching')).toBeNull();
	});

	it('gives pushed pages a Back button', () => {
		const q = (s = '') => new URLSearchParams(s);
		for (const p of ['/', '/search', '/library', '/login', '/setup']) expect(hasBack(p, q())).toBe(false);
		for (const p of ['/album/3', '/friends', '/history', '/wrapped', '/queue', '/settings']) expect(hasBack(p, q())).toBe(true);
		expect(hasBack('/settings', q('s=appearance'))).toBe(false);
	});
});
