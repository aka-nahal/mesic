import { describe, expect, it } from 'vitest';
import { lineAt, lyricsSourceLabel } from './lyrics';

describe('lyrics', () => {
	it('finds the active synced line', () => {
		const lines = [{ time_ms: 0, text: 'a' }, { time_ms: 1000, text: 'b' }, { time_ms: 2000, text: 'c' }];
		expect(lineAt(lines, -1)).toBe(-1);
		expect(lineAt(lines, 1500)).toBe(1);
		expect(lineAt(lines, 9000)).toBe(2);
	});

	it('names the source in words, not as a raw id', () => {
		expect(lyricsSourceLabel('sidecar')).toBe('Lyrics from an .lrc file next to the song');
		expect(lyricsSourceLabel('embedded')).toBe('Lyrics from the file’s tags');
		expect(lyricsSourceLabel('lrclib')).toBe('Lyrics from LRCLIB');
		expect(lyricsSourceLabel('somewhere')).toBe('Lyrics from somewhere');
	});
});
