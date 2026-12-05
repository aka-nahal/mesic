// Which runtime the UI runs in: the Tauri app, or a plain browser (the web player that the
// server serves at `/`). Browser builds talk to the same-origin /api/v1 with a session cookie.
export const isTauri = typeof window !== 'undefined' && '__TAURI_INTERNALS__' in window;

/** A phone or tablet (Android/iOS webview or browser). iPadOS reports a Mac, but with touch. */
export const isMobile =
	typeof navigator !== 'undefined' &&
	(/Android|iPhone|iPad|iPod/i.test(navigator.userAgent) || (/Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 1));

/** The Tauri desktop app (Windows, macOS, Linux): uses the wide layout from a narrower width. */
export const isDesktopApp = isTauri && !isMobile;
