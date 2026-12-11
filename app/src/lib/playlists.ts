// Playlist details: name and description checks, the cover file check, and the Save sequence of the
// Edit details sheet (PATCH, then upload or remove the cover, then refresh what shows the playlist).
import { ApiError } from './apierror';
import type { Id, Playlist } from './types';

/** Longest description the server takes, in characters (after trimming). */
export const MAX_DESCRIPTION = 300;
/** Longest name the server takes, in bytes (after trimming). */
export const MAX_NAME_BYTES = 200;
/** Largest cover upload. */
export const MAX_COVER_BYTES = 5 * 1024 * 1024;
export const COVER_TYPES = ['image/jpeg', 'image/png', 'image/webp'] as const;
export const COVER_ACCEPT = COVER_TYPES.join(',');
export const COVER_HINT = 'Pick a JPEG, PNG or WebP image up to 5 MB.';

/** Characters as the server counts them (Unicode scalar values of the trimmed text). */
export const charCount = (s: string) => [...s.trim()].length;

/** "120 / 300" under the description field. */
export const descriptionCounter = (s: string) => `${charCount(s)} / ${MAX_DESCRIPTION}`;

/** The cover file is one the server accepts; null when fine, else the message to show. */
export function checkCover(file: { type: string; size: number }): string | null {
	if (!(COVER_TYPES as readonly string[]).includes(file.type)) return COVER_HINT;
	if (file.size > MAX_COVER_BYTES || file.size <= 0) return COVER_HINT;
	return null;
}

export interface DetailsForm {
	name: string;
	description: string;
	collaborative: boolean;
}
export interface DetailsErrors {
	name?: string;
	description?: string;
}

export function checkDetails(f: DetailsForm): DetailsErrors {
	const e: DetailsErrors = {};
	const name = f.name.trim();
	if (!name) e.name = 'Give the playlist a name.';
	else if (new TextEncoder().encode(name).length > MAX_NAME_BYTES) e.name = 'That name is too long.';
	if (charCount(f.description) > MAX_DESCRIPTION) e.description = `Keep the description to ${MAX_DESCRIPTION} characters.`;
	return e;
}

export const formOf = (p: Pick<Playlist, 'name' | 'description' | 'collaborative'>): DetailsForm => ({
	name: p.name,
	description: p.description ?? '',
	collaborative: p.collaborative
});

/** Only what changed ("" clears the description); null when nothing did. */
export function detailsPatch(p: Pick<Playlist, 'name' | 'description' | 'collaborative' | 'smart_rules'>, f: DetailsForm) {
	const patch: { name?: string; description?: string; collaborative?: boolean } = {};
	const name = f.name.trim();
	if (name !== p.name) patch.name = name;
	const desc = f.description.trim();
	if (desc !== (p.description ?? '').trim()) patch.description = desc;
	// Smart playlists can't be collaborative.
	if (!p.smart_rules && f.collaborative !== p.collaborative) patch.collaborative = f.collaborative;
	return Object.keys(patch).length ? patch : null;
}

/** What happens to the cover on Save. */
export type CoverChange = { kind: 'keep' } | { kind: 'set'; file: File | Blob } | { kind: 'remove' };

export interface SaveDeps {
	updatePlaylist: (id: Id, patch: { name?: string; description?: string; collaborative?: boolean }) => Promise<unknown>;
	setPlaylistCover: (id: Id, file: Blob) => Promise<unknown>;
	removePlaylistCover: (id: Id) => Promise<unknown>;
	/** Drop cached images of the playlist cover (sidebar, tiles). */
	forgetCover: (id: Id) => void;
	/** Refresh the shared playlists list (sidebar, Library). */
	refresh: () => Promise<void>;
}

/** Save the sheet: details first, then the cover. Returns whether the cover changed. */
export async function saveDetails(p: Playlist, f: DetailsForm, cover: CoverChange, deps: SaveDeps): Promise<{ changed: boolean; coverChanged: boolean }> {
	const patch = detailsPatch(p, f);
	if (patch) await deps.updatePlaylist(p.id, patch);
	let coverChanged = false;
	try {
		if (cover.kind === 'set') {
			await deps.setPlaylistCover(p.id, cover.file);
			coverChanged = true;
		} else if (cover.kind === 'remove' && p.cover_id) {
			await deps.removePlaylistCover(p.id);
			coverChanged = true;
		}
	} finally {
		if (coverChanged || patch) {
			deps.forgetCover(p.id);
			await deps.refresh();
		}
	}
	return { changed: !!patch || coverChanged, coverChanged };
}

/** Inline text for a failed save (400 and 413 come with the server's reason). */
export function saveError(e: unknown): string {
	const status = e instanceof ApiError ? e.status : null;
	const message = e instanceof Error ? e.message : '';
	if (status === 413 || /too large/i.test(message)) return 'That image is too big. ' + COVER_HINT;
	if (/description too long/i.test(message)) return `Keep the description to ${MAX_DESCRIPTION} characters.`;
	if (/invalid name/i.test(message)) return 'That name doesn’t work. Use 1 to 200 characters.';
	if (status === 400 && /image|decode|format/i.test(message)) return 'That image couldn’t be read. ' + COVER_HINT;
	if (status === 403) return 'Only the owner can change this playlist.';
	if (message) return message;
	return 'Something went wrong. Try again.';
}

/** Overline of the playlist hero. */
export function playlistKind(p: Pick<Playlist, 'smart_rules' | 'collaborative'>): string {
	if (p.smart_rules) return 'Smart playlist';
	if (p.collaborative) return 'Collaborative playlist';
	return 'Playlist';
}

/** "42 min", "1 h 12 min", "3 h". */
export function totalDuration(ms: number): string {
	const m = Math.round(Math.max(0, ms) / 60_000);
	if (m < 60) return `${m} min`;
	const h = Math.floor(m / 60);
	const rest = m % 60;
	return rest ? `${h} h ${rest} min` : `${h} h`;
}

/** "1 song", "12 songs". */
export const songCount = (n: number) => `${n.toLocaleString('en-GB')} ${n === 1 ? 'song' : 'songs'}`;
