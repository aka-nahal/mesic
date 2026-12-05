// Keyboard for an APG tab list: ←/→ wrap, Home/End; the new tab is selected and focused.
export function tabKey<T>(e: KeyboardEvent, tabs: readonly T[], current: T, select: (t: T) => void, idOf: (t: T) => string) {
	const i = tabs.indexOf(current);
	const n = tabs.length;
	const to = e.key === 'ArrowRight' ? (i + 1) % n : e.key === 'ArrowLeft' ? (i - 1 + n) % n : e.key === 'Home' ? 0 : e.key === 'End' ? n - 1 : -1;
	if (to < 0 || !n) return;
	e.preventDefault();
	select(tabs[to]);
	document.getElementById(idOf(tabs[to]))?.focus();
}
