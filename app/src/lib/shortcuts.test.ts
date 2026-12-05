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
		for (const tag of ['INPUT', 'TEXTAREA', 'SELECT']) {
			expect(shortcutFor(k(' ', { target: el(tag) }))).toBeNull();
			expect(shortcutFor(k('k', { ctrlKey: true, target: el(tag) }))).toBeNull();
			expect(shortcutFor(k('/', { target: el(tag) }))).toBeNull();
		}
		expect(shortcutFor(k('ArrowLeft', { target: el('DIV', false, { isContentEditable: true }) }))).toBeNull();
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
});
