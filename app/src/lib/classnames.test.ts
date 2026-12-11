import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';

/** Every .svelte file under src. */
function svelteFiles(dir: string, out: string[] = []): string[] {
	for (const name of readdirSync(dir)) {
		const p = join(dir, name);
		if (statSync(p).isDirectory()) svelteFiles(p, out);
		else if (p.endsWith('.svelte')) out.push(p);
	}
	return out;
}

describe('class names', () => {
	it('never uses Tailwind utility names for design classes ("overline" draws a line over the text)', () => {
		const root = join(import.meta.dirname, '..');
		const bad: string[] = [];
		for (const f of svelteFiles(root)) {
			const src = readFileSync(f, 'utf8');
			for (const m of src.matchAll(/class="([^"]*)"/g)) if (/(^|\s)overline(\s|$)/.test(m[1])) bad.push(f);
		}
		expect(bad).toEqual([]);
		expect(readFileSync(join(root, 'app.css'), 'utf8')).not.toMatch(/^\s*\.overline\s*\{/m);
	});
});
