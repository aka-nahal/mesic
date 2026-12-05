import { describe, expect, it } from 'vitest';
import { BlobCache } from './blobcache';

function setup(max = 3) {
	const fetched: string[] = [];
	const revoked: string[] = [];
	let fail = false;
	const cache = new BlobCache(
		async (g, s) => {
			fetched.push(`${g}@${s}`);
			if (fail) throw new Error('offline');
			return `blob:${g}@${s}`;
		},
		max,
		(u) => revoked.push(u)
	);
	return { cache, fetched, revoked, setFail: (v: boolean) => (fail = v) };
}
const flush = () => new Promise((r) => setTimeout(r));

describe('BlobCache', () => {
	it('fetches once per key and shares the URL', async () => {
		const { cache, fetched } = setup();
		const a = cache.acquire('c1', 96);
		const b = cache.acquire('c1', 96);
		expect(await a.url).toBe('blob:c1@96');
		expect(await b.url).toBe('blob:c1@96');
		expect(fetched).toEqual(['c1@96']);
		expect(cache.refs('c1', 96)).toBe(2);
	});

	it('reuses the smallest larger size already cached', async () => {
		const { cache, fetched } = setup(10);
		cache.acquire('c1', 160).release();
		cache.acquire('c1', 600).release();
		expect(await cache.acquire('c1', 96).url).toBe('blob:c1@160');
		expect(await cache.acquire('c1', 300).url).toBe('blob:c1@600');
		expect(await cache.acquire('c1', 160).url).toBe('blob:c1@160');
		expect(fetched).toEqual(['c1@160', 'c1@600']);
		// a larger request than anything cached fetches
		await cache.acquire('c1', 1200).url;
		expect(fetched).toContain('c1@1200');
	});

	it('stays bounded and revokes the least recently used', async () => {
		const { cache, revoked } = setup(3);
		for (const id of ['a', 'b', 'c']) cache.acquire(id).release();
		cache.acquire('a').release(); // a is now the most recent
		cache.acquire('d').release();
		await flush();
		expect(cache.size).toBe(3);
		expect(revoked).toEqual(['blob:b@0']);
	});

	it('never revokes a URL that is still leased', async () => {
		const { cache, revoked } = setup(2);
		const held = cache.acquire('a');
		for (const id of ['b', 'c', 'd', 'e']) cache.acquire(id).release();
		await flush();
		expect(revoked).not.toContain('blob:a@0');
		expect(cache.size).toBeLessThanOrEqual(2);
		expect(await held.url).toBe('blob:a@0');
		held.release();
		held.release(); // idempotent
		expect(cache.refs('a')).toBe(0);
		cache.acquire('f').release();
		await flush();
		expect(revoked).toContain('blob:a@0');
	});

	it('goes over the bound rather than revoke leased URLs', () => {
		const { cache } = setup(2);
		const leases = ['a', 'b', 'c'].map((id) => cache.acquire(id));
		expect(cache.size).toBe(3);
		leases.forEach((l) => l.release());
		expect(cache.size).toBe(2);
	});

	it('does not cache failures', async () => {
		const { cache, fetched, setFail } = setup();
		setFail(true);
		await expect(cache.acquire('a').url).rejects.toThrow();
		await flush();
		setFail(false);
		expect(await cache.acquire('a').url).toBe('blob:a@0');
		expect(fetched).toEqual(['a@0', 'a@0']);
	});

	it('forget drops idle URLs now and leased ones on release', async () => {
		const { cache, revoked } = setup();
		const held = cache.acquire('p', 0);
		await held.url;
		cache.acquire('p', 300).release();
		cache.forget('p');
		await flush();
		expect(revoked).toEqual(['blob:p@300']);
		expect(cache.size).toBe(0);
		held.release();
		await flush();
		expect(revoked).toEqual(['blob:p@300', 'blob:p@0']);
	});
});
