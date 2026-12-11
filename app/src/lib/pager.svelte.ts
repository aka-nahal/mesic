// "Show more" paging for lists keyed by a cursor (history): the first page on start, the next on
// request. A failed page stays failed until asked again, so the page can show its error state.
import { untrack } from 'svelte';

export function createPager<T, C>(fetchPage: (cursor: C | undefined, limit: number) => Promise<T[]>, cursorOf: (last: T) => C, limit: number) {
	const s = $state({ items: [] as T[], done: false, busy: false, failed: false, started: false });
	async function more() {
		// Never tracked: calling this from an effect must not make the effect depend on the list.
		if (untrack(() => s.busy || s.done)) return;
		s.busy = true;
		s.failed = false;
		try {
			const last = untrack(() => s.items.at(-1));
			const page = await fetchPage(last === undefined ? undefined : cursorOf(last), limit);
			s.items.push(...page);
			if (page.length < limit) s.done = true;
		} catch {
			s.failed = true;
		} finally {
			s.busy = false;
			s.started = true;
		}
	}
	return Object.assign(s, { more });
}
