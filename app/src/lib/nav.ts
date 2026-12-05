// Where to go after sign-in or setup: only paths on this origin ("?next=" is user input).
export function safeNext(next: string | null | undefined, origin: string = location.origin): string {
	if (!next) return '/';
	try {
		const u = new URL(next, origin);
		return u.origin === origin ? u.pathname + u.search + u.hash : '/';
	} catch {
		return '/';
	}
}

/** Clicks that arrive this soon after a step change are the tail of a double-click. */
export const STEP_GUARD_MS = 400;
/** Drops pointer clicks on a new step's button right after the step changed (Enter still works). */
export function stepGuard(changedAt: number, e: MouseEvent, now = performance.now()) {
	if (e.detail > 0 && now - changedAt < STEP_GUARD_MS) {
		e.preventDefault();
		e.stopImmediatePropagation();
		return true;
	}
	return false;
}
