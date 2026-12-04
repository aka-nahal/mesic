// Small localStorage helpers for per-device preferences (never secrets).
export function load<T>(key: string, fallback: T): T {
	try {
		const v = localStorage.getItem(key);
		return v ? { ...fallback, ...JSON.parse(v) } : fallback;
	} catch {
		return fallback;
	}
}
export function save(key: string, value: unknown) {
	try {
		localStorage.setItem(key, JSON.stringify(value));
	} catch {
		/* storage unavailable */
	}
}
