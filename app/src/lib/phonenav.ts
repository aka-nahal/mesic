// Phone navigation: which bottom tab a page belongs to, and which pages get a Back button.
// Home, Search and Library are tabs; everything else is pushed over the tab it was opened from
// (Friends, History and Wrapped live under Library on phones).

const UNDER_LIBRARY = ['/friends', '/history', '/wrapped'];
const within = (path: string, root: string) => path === root || path.startsWith(`${root}/`);

/** The tab `path` belongs to, or null for pages opened from any tab (album, artist, settings...). */
export function tabOf(path: string): string | null {
	if (path === '/') return '/';
	for (const r of ['/search', '/library']) if (within(path, r)) return r;
	if (UNDER_LIBRARY.some((p) => within(path, p))) return '/library';
	return null;
}

/** The tab to light up: the page's own, else the one it was opened from. */
export const activeTab = (path: string, lastTab: string) => tabOf(path) ?? lastTab;

/** A page pushed over a tab: phones show a Back button (an installed web app has no browser one). */
export function hasBack(path: string, search: URLSearchParams): boolean {
	if (path === '/' || path === '/search' || path === '/library') return false;
	if (['/login', '/setup', '/now'].includes(path)) return false;
	// A settings category has its own Back (to the list).
	if (path === '/settings' && search.has('s')) return false;
	return true;
}
