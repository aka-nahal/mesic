// Desktop keyboard shortcuts (app and web player). Nothing fires while typing in a field, and
// keys that a focused control uses itself (Space on a button, arrows in tabs) are left alone.
export type Shortcut = 'toggle' | 'back' | 'forward' | 'prev' | 'next' | 'search' | 'settings' | 'volume-up' | 'volume-down' | 'fullscreen' | 'escape';

type Target = { tagName?: string; type?: string; isContentEditable?: boolean; closest?(s: string): unknown } | null;
interface Key { key: string; code?: string; ctrlKey?: boolean; metaKey?: boolean; altKey?: boolean; shiftKey?: boolean; repeat?: boolean; isComposing?: boolean; defaultPrevented?: boolean; target: unknown }

export const SEEK_STEP_MS = 5000;
/** Ctrl+↑/↓ volume step. */
export const VOLUME_STEP = 0.05;

/** Input types that take typed text (keys belong to the field). */
const TEXT_INPUTS = new Set(['', 'text', 'search', 'email', 'password', 'url', 'number', 'tel', 'date', 'datetime-local', 'month', 'time', 'week']);

/** Typing in a text field, textarea, select or contenteditable (not a slider or checkbox). */
export function isTyping(target: unknown): boolean {
	const t = target as Target;
	if (!t?.tagName) return false;
	const tag = t.tagName.toUpperCase();
	if (tag === 'INPUT') return TEXT_INPUTS.has((t.type ?? '').toLowerCase());
	return tag === 'TEXTAREA' || tag === 'SELECT' || !!t.isContentEditable;
}

const isRange = (t: Target) => t?.tagName?.toUpperCase() === 'INPUT' && t.type?.toLowerCase() === 'range';
const activates = (t: Target) =>
	!!t?.closest?.('button, a[href], summary, label, input, [role="button"], [role="tab"], [role="switch"], [role="checkbox"], [role="radio"], [role="menuitem"], [role="option"]');
/** Elements where a letter key does something of their own (menus with type-ahead, listboxes). */
const activatesText = (t: Target) => !!t?.closest?.('[role="menu"], [role="listbox"]');
const usesArrows = (t: Target) => isRange(t) || !!t?.closest?.('[role="tablist"], [role="radiogroup"], [role="listbox"], [role="menu"], [role="slider"]');

export function shortcutFor(e: Key): Shortcut | null {
	if (e.defaultPrevented || e.isComposing || isTyping(e.target)) return null;
	const t = e.target as Target;
	const mod = !!(e.ctrlKey || e.metaKey);
	if (mod && !e.altKey) {
		if (e.key.toLowerCase() === 'k') return 'search';
		if (e.key === ',') return 'settings';
		// Arrows take Ctrl only: Cmd+arrows are the browser's own (Back/Forward, top/bottom on a Mac).
		if (e.shiftKey || e.metaKey || usesArrows(t)) return null;
		if (e.key === 'ArrowLeft') return e.repeat ? null : 'prev';
		if (e.key === 'ArrowRight') return e.repeat ? null : 'next';
		if (e.key === 'ArrowUp') return 'volume-up';
		if (e.key === 'ArrowDown') return 'volume-down';
		return null;
	}
	if (mod || e.altKey) return null;
	if (e.key === 'Escape') return 'escape';
	if ((e.key === 'f' || e.key === 'F') && !e.shiftKey) return e.repeat || activatesText(t) ? null : 'fullscreen';
	if (e.key === '/' && !e.shiftKey) return 'search';
	// Space on a slider (the seek bar, volume) has no native action: it plays/pauses.
	if ((e.key === ' ' || e.code === 'Space') && !e.shiftKey) return e.repeat || (!isRange(t) && activates(t)) ? null : 'toggle';
	if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
		if (usesArrows(t)) return null;
		const left = e.key === 'ArrowLeft';
		if (e.shiftKey) return e.repeat ? null : left ? 'prev' : 'next';
		return left ? 'back' : 'forward';
	}
	return null;
}
