import { describe, expect, it } from 'vitest';
import { assembleSections, dayLabel, dayPart, greeting, GLOW, homeDate, quickPicks, spotlightAlbums } from './greeting';
import type { Album, HomeSection, Item, Mix, Track } from './types';

const at = (h: number, m = 0) => new Date(2026, 11, 10, h, m);

describe('greeting', () => {
	it('splits the day at 5, 12, 17 and 22', () => {
		expect(dayPart(at(4, 59))).toBe('night');
		expect(dayPart(at(5))).toBe('morning');
		expect(dayPart(at(11, 59))).toBe('morning');
		expect(dayPart(at(12))).toBe('afternoon');
		expect(dayPart(at(16, 59))).toBe('afternoon');
		expect(dayPart(at(17))).toBe('evening');
		expect(dayPart(at(21, 59))).toBe('evening');
		expect(dayPart(at(22))).toBe('night');
		expect(dayPart(at(0))).toBe('night');
	});
	it('greets by name, or without one', () => {
		expect(greeting(at(8), 'sam')).toBe('Good morning, sam');
		expect(greeting(at(13), 'sam')).toBe('Good afternoon, sam');
		expect(greeting(at(19), '  ')).toBe('Good evening');
		expect(greeting(at(23), null)).toBe('Good night');
	});
	it('writes the date like the app', () => {
		expect(homeDate(new Date(2026, 11, 10))).toBe('Thursday 10 December');
		expect(homeDate(new Date(2026, 0, 1))).toBe('Thursday 1 January');
	});
	it('has two glow colours for every part of the day', () => {
		for (const p of ['morning', 'afternoon', 'evening', 'night'] as const) expect(GLOW[p]).toHaveLength(2);
	});
});


const alb = (id: number): Item => ({ kind: 'album', id, title: `A${id}`, artist_id: 1, artist: 'X', year: 2000, genre: null, track_count: 1, duration_ms: 1, cover_id: null });
const trk = { id: 1 } as Track;
const mix = (id: string, n = 1): Mix => ({ id, title: id, description: '', tracks: Array(n).fill(trk), cover_ids: [] });
const sec = (id: string, items: Item[]): HomeSection => ({ id, title: id, items });

describe('home feed', () => {
	it('drops empty sections and injects Made for you after the second', () => {
		const s = assembleSections([sec('a', [alb(1)]), sec('b', []), sec('c', [alb(2)]), sec('d', [alb(3)])], [mix('m1'), mix('empty', 0)]);
		expect(s.map((x) => x.id)).toEqual(['a', 'c', 'made_for_you', 'd']);
		expect(s[2].items.map((i) => i.id)).toEqual(['m1']);
	});
	it('does not inject when the feed has mixes or there are none', () => {
		const withMix = [sec('a', [{ ...mix('x'), kind: 'mix' }])];
		expect(assembleSections(withMix, [mix('m1')])).toHaveLength(1);
		expect(assembleSections([sec('a', [alb(1)])], [])).toHaveLength(1);
	});
	it('fills quick picks without repeats, in the app order', () => {
		const sections = [sec('jump_back_in', [alb(1), alb(2), alb(3), alb(4), alb(5)]), sec('made_for_you', [{ ...mix('m1'), kind: 'mix' }])];
		const playlists = [{ id: 9, name: 'P' }] as never[];
		const newest = [alb(1), alb(7)] as unknown as Album[];
		const picks = quickPicks(sections, playlists, newest, 7);
		expect(picks.map((i) => `${i.kind}${i.id}`)).toEqual(['album1', 'album2', 'album3', 'album4', 'mixm1', 'playlist9', 'album5']);
		expect(quickPicks(sections, playlists, newest, 20).map((i) => `${i.kind}${i.id}`).at(-1)).toBe('album7');
	});
	it('takes spotlight albums from the feed, else the newest', () => {
		expect(spotlightAlbums([sec('new_in_library', [alb(3), alb(4)])], [], 1).map((a) => a.id)).toEqual([3]);
		expect(spotlightAlbums([], [alb(8)] as unknown as Album[]).map((a) => a.id)).toEqual([8]);
	});
});

describe('history days', () => {
	const now = new Date(2026, 11, 10, 9, 0);
	it('names today and yesterday by calendar day', () => {
		expect(dayLabel(new Date(2026, 11, 10, 0, 5), now)).toBe('Today');
		expect(dayLabel(new Date(2026, 11, 9, 23, 59), now)).toBe('Yesterday');
	});
	it('writes older days in full, with the year when it differs', () => {
		expect(dayLabel(new Date(2026, 11, 7, 12), now)).toBe('Monday 7 December');
		expect(dayLabel(new Date(2025, 11, 31, 12), now)).toBe('Wednesday 31 December 2025');
	});
});
