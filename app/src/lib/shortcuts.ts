// Desktop keyboard shortcuts (app and web player). Nothing fires while typing in a field, and
// keys that a focused control uses itself (Space on a button, arrows in tabs) are left alone.
export type Shortcut = 'toggle' | 'back' | 'forward' | 'prev' | 'next' | 'search' | 'settings';

type Target = { tagName?: string; isContentEditable?: boolean; getAttribute?(n: string): string | null; closest?(s: string): unknown } | null;
interface Key { key: string; code?: string; ctrlKey?: boolean; metaKey?: boolean; altKey?: boolean; shiftKey?: boolean; repeat?: boolean; isComposing?: boolean; defaultPrevented?: boolean; target: unknown }

export const SEEK_STEP_MS = 5000;

/** Typing in a text field, select or contenteditable. */
export function isTyping(target: unknown): boolean {
	const t = target as Target;
	if (!t?.tagName) return false;
	const tag = t.tagName.toUpperCase();
	return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || !!t.isContentEditable;
}

const activates = (t: Target) => !!t?.closest?.('button, a[href], summary, label, [role="button"], [role="tab"], [role="switch"], [role="checkbox"], [role="radio"], [role="menuitem"], [role="option"]');
const usesArrows = (t: Target) => !!t?.closest?.('[role="tablist"], [role="radiogroup"], [role="listbox"], [role="menu"], [role="slider"]');

export function shortcutFor(e: Key): Shortcut | null {
	if (e.defaultPrevented || e.isComposing || isTyping(e.target)) return null;
	const t = e.target as Target;
	const mod = !!(e.ctrlKey || e.metaKey);
	if (mod && !e.altKey) {
		if (e.key.toLowerCase() === 'k') return 'search';
		if (e.key === ',') return 'settings';
		return null;
	}
	if (mod || e.altKey) return null;
	if (e.key === '/' && !e.shiftKey) return 'search';
	if ((e.key === ' ' || e.code === 'Space') && !e.shiftKey) return activates(t) || e.repeat ? null : 'toggle';
	if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
		if (usesArrows(t)) return null;
		const left = e.key === 'ArrowLeft';
		if (e.shiftKey) return e.repeat ? null : left ? 'prev' : 'next';
		return left ? 'back' : 'forward';
	}
	return null;
}
