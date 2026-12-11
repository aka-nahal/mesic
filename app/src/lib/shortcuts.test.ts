import { describe, expect, it } from 'vitest';
import { shortcutFor } from './shortcuts';

const el = (tagName: string, matches = false, extra: object = {}) => ({ tagName, closest: () => (matches ? {} : null), ...extra });
const body = el('BODY');
const k = (key: string, o: object = {}) => ({ key, target: body, ...o });

describe('shortcutFor', () => {
	it('maps the playback keys', () => {
		expect(shortcutFor(k(' ', { code: 'Space' }))).toBe('toggle');
		expect(shortcutFor(k('ArrowLeft'))).toBe('back');
		expect(shortcutFor(k('ArrowRight'))).toBe('forward');
		expect(shortcutFor(k('ArrowLeft', { shiftKey: true }))).toBe('prev');
		expect(shortcutFor(k('ArrowRight', { shiftKey: true }))).toBe('next');
	});
	it('maps search and settings', () => {
		expect(shortcutFor(k('k', { ctrlKey: true }))).toBe('search');
		expect(shortcutFor(k('K', { metaKey: true }))).toBe('search');
		expect(shortcutFor(k('/'))).toBe('search');
		expect(shortcutFor(k(',', { ctrlKey: true }))).toBe('settings');
		expect(shortcutFor(k(',', { metaKey: true }))).toBe('settings');
	});
	it('ignores keys while typing', () => {
		for (const tag of ['TEXTAREA', 'SELECT']) {
			expect(shortcutFor(k(' ', { target: el(tag) }))).toBeNull();
			expect(shortcutFor(k('k', { ctrlKey: true, target: el(tag) }))).toBeNull();
			expect(shortcutFor(k('/', { target: el(tag) }))).toBeNull();
		}
		expect(shortcutFor(k('ArrowLeft', { target: el('DIV', false, { isContentEditable: true }) }))).toBeNull();
	});
	it('handles Space and the search keys on a slider but leaves its arrows native', () => {
		const range = { tagName: 'INPUT', type: 'range', closest: (sel: string) => (sel.includes('input') || sel.includes('label') ? {} : null) };
		expect(shortcutFor(k(' ', { code: 'Space', target: range }))).toBe('toggle');
		expect(shortcutFor(k('/', { target: range }))).toBe('search');
		expect(shortcutFor(k('k', { ctrlKey: true, target: range }))).toBe('search');
		expect(shortcutFor(k(',', { ctrlKey: true, target: range }))).toBe('settings');
		expect(shortcutFor(k('ArrowLeft', { target: range }))).toBeNull();
		expect(shortcutFor(k('ArrowRight', { shiftKey: true, target: range }))).toBeNull();
	});
	it('treats only text-like inputs as typing', () => {
		for (const type of ['text', 'search', 'email', 'password', 'url', 'number', 'tel', ''])
			expect(shortcutFor(k('/', { target: el('INPUT', false, { type }) }))).toBeNull();
		const box = el('INPUT', true, { type: 'checkbox' });
		expect(shortcutFor(k('/', { target: box }))).toBe('search');
		expect(shortcutFor(k(' ', { target: box }))).toBeNull(); // Space toggles the checkbox
	});
	it('leaves Space to focused buttons and arrows to tabs and sliders', () => {
		expect(shortcutFor(k(' ', { target: el('BUTTON', true) }))).toBeNull();
		expect(shortcutFor(k('ArrowRight', { target: el('BUTTON', true) }))).toBeNull();
	});
	it('ignores other combos and handled events', () => {
		expect(shortcutFor(k(' ', { defaultPrevented: true }))).toBeNull();
		expect(shortcutFor(k('ArrowLeft', { altKey: true }))).toBeNull();
		expect(shortcutFor(k('s', { ctrlKey: true }))).toBeNull();
		expect(shortcutFor(k('a'))).toBeNull();
	});

	it('maps the volume, track, full-screen and escape keys', () => {
		expect(shortcutFor(k('ArrowUp', { ctrlKey: true }))).toBe('volume-up');
		expect(shortcutFor(k('ArrowDown', { ctrlKey: true }))).toBe('volume-down');
		expect(shortcutFor(k('ArrowLeft', { ctrlKey: true }))).toBe('prev');
		expect(shortcutFor(k('ArrowRight', { ctrlKey: true }))).toBe('next');
		expect(shortcutFor(k('ArrowRight', { ctrlKey: true, repeat: true }))).toBeNull();
		// Cmd+arrows stay the browser's (Back/Forward, scroll to top/bottom).
		for (const key of ['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown']) expect(shortcutFor(k(key, { metaKey: true }))).toBeNull();
		expect(shortcutFor(k('f'))).toBe('fullscreen');
		expect(shortcutFor(k('F'))).toBe('fullscreen');
		expect(shortcutFor(k('F', { shiftKey: true }))).toBeNull();
		expect(shortcutFor(k('f', { ctrlKey: true }))).toBeNull();
		expect(shortcutFor(k('Escape'))).toBe('escape');
		expect(shortcutFor(k('f', { target: el('INPUT', false, { type: 'text' }) }))).toBeNull();
		expect(shortcutFor(k('ArrowUp'))).toBeNull();
	});
});
