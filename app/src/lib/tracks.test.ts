import { describe, expect, it, vi } from 'vitest';

const paths: string[] = [];
vi.mock('./rest', () => ({
	rest: async (_m: string, path: string, _b: unknown, guest = false) => {
		paths.push(`${guest ? 'guest ' : ''}${path}`);
		if (path.startsWith('group/OLD/')) throw new Error('404');
		return { id: Number(path.split('/').pop()) };
	}
}));
const { getSessionTrack } = await import('./tracks');

describe('session tracks', () => {
	it('guests read them through the session with the guest pass', async () => {
		expect((await getSessionTrack('ABC', 1, true))?.id).toBe(1);
		expect(paths).toEqual(['guest group/ABC/tracks/1']);
	});
	it('members fall back to the library on servers without the endpoint', async () => {
		paths.length = 0;
		expect((await getSessionTrack('OLD', 2, false))?.id).toBe(2);
		expect(paths).toEqual(['group/OLD/tracks/2', 'tracks/2']);
	});
});
