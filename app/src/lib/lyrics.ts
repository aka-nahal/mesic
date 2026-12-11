import type { LyricLine } from './types';

/** Index of the synced line active at `ms` (last line whose time <= ms), or -1. Lines are sorted by time. */
export function lineAt(lines: LyricLine[], ms: number): number {
	let lo = 0, hi = lines.length - 1, found = -1;
	while (lo <= hi) {
		const mid = (lo + hi) >> 1;
		const t = lines[mid].time_ms;
		if (t !== null && t <= ms) { found = mid; lo = mid + 1; } else hi = mid - 1;
	}
	return found;
}

/** Footer line naming where the lyrics came from (the server sends a short source id). */
export function lyricsSourceLabel(source: string): string {
	switch (source) {
		case 'embedded':
			return 'Lyrics from the file’s tags';
		case 'sidecar':
			return 'Lyrics from an .lrc file next to the song';
		case 'lrclib':
			return 'Lyrics from LRCLIB';
		case '':
			return 'Lyrics';
		default:
			return `Lyrics from ${source}`;
	}
}
