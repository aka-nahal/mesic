import { describe, expect, it } from 'vitest';
import { emptyForm, fromRules, newRow, toRules } from './smartrules';

describe('smart playlist rules', () => {
	it('builds the server JSON', () => {
		const f = emptyForm();
		f.match = 'any';
		f.rows = [
			{ ...newRow('genre'), value: ' rock ' },
			{ field: 'year', op: 'between', value: '1999', value2: '1990' },
			{ field: 'last_played', op: 'not_in_last_days', value: '30', value2: '' },
			{ field: 'liked', op: 'eq', value: 'false', value2: '' }
		];
		f.sort = 'play_count';
		f.order = 'desc';
		f.limit = '100';
		const json = toRules(f);
		expect(json).toEqual({
			match: 'any', limit: 100, sort: 'play_count', order: 'desc',
			rules: [
				{ field: 'genre', op: 'contains', value: 'rock' },
				{ field: 'year', op: 'between', value: [1990, 1999] },
				{ field: 'last_played', op: 'not_in_last_days', value: 30 },
				{ field: 'liked', op: 'eq', value: false }
			]
		});
		expect(toRules(fromRules(json))).toEqual(json);
	});
	it('rejects bad rows', () => {
		const f = emptyForm();
		expect(() => toRules(f)).toThrow('Rule 1: enter a value');
		f.rows = [{ field: 'year', op: 'gt', value: '19x', value2: '' }];
		expect(() => toRules(f)).toThrow('whole number');
		f.rows = [];
		expect(() => toRules(f)).toThrow('at least one');
	});
});
