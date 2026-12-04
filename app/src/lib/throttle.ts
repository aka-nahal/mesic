/** Trailing-edge throttle: at most one call per `ms`; the last request always goes out. */
export function throttle(fn: () => void, ms: number, now: () => number = Date.now) {
	let last = -Infinity;
	let timer: ReturnType<typeof setTimeout> | undefined;
	return () => {
		const wait = last + ms - now();
		if (wait <= 0) {
			clearTimeout(timer);
			timer = undefined;
			last = now();
			fn();
		} else if (!timer) {
			timer = setTimeout(() => {
				timer = undefined;
				last = now();
				fn();
			}, wait);
		}
	};
}
