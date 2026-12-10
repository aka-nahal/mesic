/** A phone or tablet browser. iPadOS reports a Mac, but with touch. */
export const isMobile =
	typeof navigator !== 'undefined' &&
	(/Android|iPhone|iPad|iPod/i.test(navigator.userAgent) || (/Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 1));
