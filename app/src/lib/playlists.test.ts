import { describe, expect, it, vi } from 'vitest';
import { ApiError } from './apierror';
import {
	checkCover,
	checkDetails,
	COVER_HINT,
	descriptionCounter,
	detailsPatch,
	formOf,
	MAX_COVER_BYTES,
	playlistKind,
	saveDetails,
	saveError,
	songCount,
	totalDuration,
	type SaveDeps
} from './playlists';
import type { Playlist } from './types';

const base: Playlist = {
	id: 7, name: 'Late Night Drive', owner_id: 1, owner: 'admin', track_count: 12, duration_ms: 420_000,
	collaborative: false, smart_rules: null, cover_id: null, description: null
};

function deps(): SaveDeps & { calls: string[] } {
	const calls: string[] = [];
	return {
		calls,
		updatePlaylist: vi.fn(async (_id, patch) => void calls.push(`patch ${JSON.stringify(patch)}`)),
		setPlaylistCover: vi.fn(async () => void calls.push('upload')),
		removePlaylistCover: vi.fn(async () => void calls.push('remove')),
		forgetCover: vi.fn(() => void calls.push('forget')),
		refresh: vi.fn(async () => void calls.push('refresh'))
	};
}

describe('playlist details', () => {
	it('checks the cover type and size', () => {
		expect(checkCover({ type: 'image/png', size: 1000 })).toBeNull();
		expect(checkCover({ type: 'image/webp', size: MAX_COVER_BYTES })).toBeNull();
		expect(checkCover({ type: 'image/gif', size: 1000 })).toBe(COVER_HINT);
		expect(checkCover({ type: 'image/jpeg', size: MAX_COVER_BYTES + 1 })).toBe(COVER_HINT);
		expect(checkCover({ type: 'image/jpeg', size: 0 })).toBe(COVER_HINT);
	});

	it('counts description characters like the server (trimmed, by code point)', () => {
		expect(descriptionCounter('  hello  ')).toBe('5 / 300');
		expect(descriptionCounter('🎧🎧')).toBe('2 / 300');
		expect(checkDetails({ name: 'x', description: 'a'.repeat(300), collaborative: false })).toEqual({});
		expect(checkDetails({ name: 'x', description: 'a'.repeat(301), collaborative: false }).description).toMatch(/300/);
		expect(checkDetails({ name: '   ', description: '', collaborative: false }).name).toBeTruthy();
		expect(checkDetails({ name: 'é'.repeat(101), description: '', collaborative: false }).name).toBeTruthy();
	});

	it('patches only what changed and clears a description with ""', () => {
		expect(detailsPatch(base, formOf(base))).toBeNull();
		expect(detailsPatch(base, { ...formOf(base), description: '  Songs for the road ' })).toEqual({ description: 'Songs for the road' });
		expect(detailsPatch({ ...base, description: 'old' }, { ...formOf(base), description: '' })).toEqual({ description: '' });
		expect(detailsPatch(base, { name: ' New ', description: '', collaborative: true })).toEqual({ name: 'New', collaborative: true });
		// Smart playlists never get the collaborative flag.
		expect(detailsPatch({ ...base, smart_rules: {} }, { ...formOf(base), collaborative: true })).toBeNull();
	});

	it('saves details, then the cover, then refreshes', async () => {
		const d = deps();
		const file = new Blob(['x'], { type: 'image/png' });
		const r = await saveDetails(base, { ...formOf(base), description: 'Hi' }, { kind: 'set', file }, d);
		expect(r).toEqual({ changed: true, coverChanged: true });
		expect(d.calls).toEqual(['patch {"description":"Hi"}', 'upload', 'forget', 'refresh']);
	});

	it('removes a custom cover only when one is set; nothing to do sends nothing', async () => {
		let d = deps();
		expect(await saveDetails(base, formOf(base), { kind: 'remove' }, d)).toEqual({ changed: false, coverChanged: false });
		expect(d.calls).toEqual([]);
		d = deps();
		await saveDetails({ ...base, cover_id: 'c1' }, formOf(base), { kind: 'remove' }, d);
		expect(d.calls).toEqual(['remove', 'forget', 'refresh']);
	});

	it('still refreshes after the details saved but the upload failed', async () => {
		const d = deps();
		d.setPlaylistCover = vi.fn(async () => {
			throw new ApiError(400, 'bad_request', 'image too large (max 5 MB)');
		});
		await expect(saveDetails(base, { ...formOf(base), name: 'B' }, { kind: 'set', file: new Blob(['x']) }, d)).rejects.toThrow(/too large/);
		expect(d.calls).toEqual(['patch {"name":"B"}', 'forget', 'refresh']);
	});

	it('turns server errors into plain messages', () => {
		expect(saveError(new ApiError(413, 'http_error', 'Server returned 413'))).toMatch(/too big/);
		expect(saveError(new ApiError(400, 'bad_request', 'image too large (max 5 MB)'))).toMatch(/too big/);
		expect(saveError(new ApiError(400, 'bad_request', 'description too long (max 300 characters)'))).toMatch(/300 characters/);
		expect(saveError(new ApiError(400, 'bad_request', 'invalid name'))).toMatch(/1 to 200/);
		expect(saveError(new ApiError(400, 'bad_request', 'could not decode image'))).toMatch(/couldn’t be read/);
	});

	it('labels the hero', () => {
		expect(playlistKind(base)).toBe('Playlist');
		expect(playlistKind({ ...base, collaborative: true })).toBe('Collaborative playlist');
		expect(playlistKind({ ...base, smart_rules: { rules: [] } })).toBe('Smart playlist');
		expect(totalDuration(42 * 60_000)).toBe('42 min');
		expect(totalDuration(72 * 60_000)).toBe('1 h 12 min');
		expect(totalDuration(180 * 60_000)).toBe('3 h');
		expect(songCount(1)).toBe('1 song');
		expect(songCount(1200)).toBe('1,200 songs');
	});
});
