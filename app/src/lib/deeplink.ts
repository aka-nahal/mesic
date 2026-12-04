// Links opened into the app (mesic://join/<code>, mesic://lastfm?token=...).
import { getCurrent, onOpenUrl } from '@tauri-apps/plugin-deep-link';
import { routeFor } from './invite';

let started = false;
export async function initDeepLinks(go: (path: string) => void) {
	if (started) return;
	started = true;
	const handle = (urls: string[] | null) => {
		for (const u of urls ?? []) {
			const p = routeFor(u);
			if (p) return go(p);
		}
	};
	try {
		handle(await getCurrent());
		await onOpenUrl(handle);
	} catch {
		/* deep links unavailable (plugin missing on this platform) */
	}
}
