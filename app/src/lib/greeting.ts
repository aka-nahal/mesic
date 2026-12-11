// Home's header: the greeting and date for the time of day, and the colours of the soft glow
// behind it (morning peach to pink, afternoon pink to violet, evening violet to deep blue, night
// deep blue), plus the pure parts of assembling the feed (sections, quick picks, spotlight).
import type { Album, HomeSection, Item, Mix, Playlist } from './types';

export type DayPart = 'morning' | 'afternoon' | 'evening' | 'night';

/** 5–12 morning, 12–17 afternoon, 17–22 evening, otherwise night. */
export function dayPart(d: Date): DayPart {
	const h = d.getHours();
	if (h >= 5 && h < 12) return 'morning';
	if (h >= 12 && h < 17) return 'afternoon';
	if (h >= 17 && h < 22) return 'evening';
	return 'night';
}

const WORDS: Record<DayPart, string> = { morning: 'Good morning', afternoon: 'Good afternoon', evening: 'Good evening', night: 'Good night' };

/** "Good evening, sam" (just the greeting without a name). */
export function greeting(d: Date, name?: string | null): string {
	const g = WORDS[dayPart(d)];
	const n = name?.trim();
	return n ? `${g}, ${n}` : g;
}

const DAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/** "Thursday 10 December" (shown as an overline, upper case). */
export const homeDate = (d: Date) => `${DAYS[d.getDay()]} ${d.getDate()} ${MONTHS[d.getMonth()]}`;

const startOfDay = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();

/** History's day headers: "Today", "Yesterday", then "Monday 7 December" (with the year when it isn't this one). */
export function dayLabel(at: Date, now = new Date()): string {
	const days = Math.round((startOfDay(now) - startOfDay(at)) / 86_400_000);
	if (days === 0) return 'Today';
	if (days === 1) return 'Yesterday';
	return `${homeDate(at)}${at.getFullYear() !== now.getFullYear() ? ` ${at.getFullYear()}` : ''}`;
}

/** The two glow colours for a part of the day (first top left, second top right). */
export const GLOW: Record<DayPart, [string, string]> = {
	morning: ['#FFB199', '#F28DB5'],
	afternoon: ['#E0558A', '#7B5CFF'],
	evening: ['#7B5CFF', '#2B3A9E'],
	night: ['#2B3A9E', '#3A1E7A']
};

// ---------- the rest of Home's assembly ----------


/** Known `/home` section ids (crates/server/src/api.rs `home`). */
export const SECTION = {
	jumpBackIn: 'jump_back_in',
	recentlyPlayed: 'recently_played',
	madeForYou: 'made_for_you',
	newInLibrary: 'new_in_library',
	topSongsMonth: 'top_songs_month',
	forgottenFavorites: 'forgotten_favorites'
} as const;

/** The small line above a section title, like the app. */
export const SECTION_OVERLINE: Record<string, string> = {
	[SECTION.jumpBackIn]: 'Albums you were playing',
	[SECTION.recentlyPlayed]: 'Pick up the thread',
	[SECTION.madeForYou]: 'Mixed from your listening',
	[SECTION.newInLibrary]: 'Fresh arrivals',
	[SECTION.topSongsMonth]: 'Your month in music',
	[SECTION.forgottenFavorites]: 'Liked, not played lately'
};

/** Non-empty sections in server order; "Made for you" from /mixes after the second when the feed has no mixes. */
export function assembleSections(sections: HomeSection[], mixes: Mix[]): HomeSection[] {
	const out = sections.filter((s) => s.items.length);
	const hasMixes = out.some((s) => s.items.some((i) => i.kind === 'mix'));
	const playable = mixes.filter((m) => m.tracks.length);
	if (!hasMixes && playable.length) {
		out.splice(Math.min(2, out.length), 0, { id: SECTION.madeForYou, title: 'Made for you', items: playable.map((m) => ({ ...m, kind: 'mix' as const })) });
	}
	return out;
}

const itemKey = (i: Item) => `${i.kind}:${i.id}`;

/** Quick picks after the Liked Songs tile: albums you were playing, mixes, playlists, then new albums; no repeats. */
export function quickPicks(sections: HomeSection[], playlists: Playlist[], newest: Album[], count: number): Item[] {
	const out: Item[] = [];
	const seen = new Set<string>();
	const add = (i: Item) => {
		if (out.length < count && !seen.has(itemKey(i))) {
			seen.add(itemKey(i));
			out.push(i);
		}
	};
	const jump = sections.find((s) => s.id === SECTION.jumpBackIn)?.items ?? [];
	jump.slice(0, Math.floor(count / 2) + 1).forEach(add);
	sections.flatMap((s) => s.items.filter((i) => i.kind === 'mix')).slice(0, 2).forEach(add);
	playlists.slice(0, 2).forEach((p) => add({ ...p, kind: 'playlist' }));
	jump.forEach(add);
	newest.forEach((a) => add({ ...a, kind: 'album' }));
	return out;
}

/** Spotlight albums: the feed's newest, else the album list's, at most `max`. */
export function spotlightAlbums(sections: HomeSection[], newest: Album[], max = 5): Album[] {
	const fromFeed = (sections.find((s) => s.id === SECTION.newInLibrary)?.items ?? []).filter((i): i is Item & { kind: 'album' } => i.kind === 'album');
	return (fromFeed.length ? fromFeed : newest).slice(0, max);
}
