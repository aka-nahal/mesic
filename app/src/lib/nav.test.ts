import { describe, expect, it } from 'vitest';
import { safeNext, stepGuard } from './nav';

const O = 'https://music.example.com';
describe('safeNext', () => {
	it('keeps same-origin paths', () => {
		expect(safeNext('/join/ABC123', O)).toBe('/join/ABC123');
		expect(safeNext('/settings?s=about#x', O)).toBe('/settings?s=about#x');
		expect(safeNext(`${O}/library`, O)).toBe('/library');
	});
	it('rejects other origins and odd schemes', () => {
		for (const bad of ['//evil.example', '/\\evil.example', '\\\\evil.example', '/\t/evil.example', ' //evil.example', 'https://evil.example/x', 'javascript:alert(1)', 'http://music.example.com/x'])
			expect(safeNext(bad, O)).toBe('/');
	});
	it('defaults to home', () => {
		expect(safeNext(null, O)).toBe('/');
		expect(safeNext('', O)).toBe('/');
	});
});

describe('stepGuard', () => {
	const ev = (detail: number) => {
		const e = { detail, prevented: false, preventDefault() { this.prevented = true; }, stopImmediatePropagation() {} };
		return e as unknown as MouseEvent & { prevented: boolean };
	};
	it('drops a quick second mouse click, not Enter or later clicks', () => {
		expect(stepGuard(1000, ev(2), 1200)).toBe(true);
		expect(stepGuard(1000, ev(0), 1200)).toBe(false); // Enter: implicit submit has detail 0
		expect(stepGuard(1000, ev(1), 1500)).toBe(false);
	});
});
