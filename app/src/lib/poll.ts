// Repeats a purely visual refresh (friend activity…) while the page is visible: nothing runs
// while the window is minimised or the tab hidden, and coming back refreshes right away when
// the last run is older than the interval.
export function pollVisible(fn: () => void, ms: number): () => void {
	let last = 0;
	const run = () => {
		last = Date.now();
		fn();
	};
	const visible = () => typeof document === 'undefined' || document.visibilityState !== 'hidden';
	if (visible()) run(); // hidden at start: the first run waits for the page to show
	const t = setInterval(() => visible() && run(), ms);
	const onVis = () => visible() && Date.now() - last >= ms && run();
	document.addEventListener('visibilitychange', onVis);
	return () => {
		clearInterval(t);
		document.removeEventListener('visibilitychange', onVis);
	};
}
