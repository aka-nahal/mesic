// Bounded cache of blob: URLs (cover art in the app, playlist covers), least recently used out.
// Every <img> that shows a URL holds a lease (Cover.svelte acquires on mount or when its id
// changes and releases on destroy), and only URLs nobody holds are revoked, so a mounted image
// never loses its picture. A request can reuse a larger size of the same image already cached.

export interface Lease {
	url: Promise<string | null>;
	/** Give the URL back (idempotent). */
	release(): void;
}

interface Entry {
	key: string;
	group: string;
	size: number;
	url: Promise<string | null>;
	refs: number;
	/** Dropped from the cache while leased: revoked on the last release. */
	detached: boolean;
}

export class BlobCache {
	/** Insertion order is recency: the first entry is the least recently used. */
	private entries = new Map<string, Entry>();
	private groups = new Map<string, Set<Entry>>();

	constructor(
		private fetch: (group: string, size: number) => Promise<string | null>,
		readonly max = 150,
		private revoke: (url: string) => void = (u) => URL.revokeObjectURL(u)
	) {}

	get size() {
		return this.entries.size;
	}

	/** A URL for `group` at `size` or larger; hold it until `release()`. */
	acquire(group: string, size = 0): Lease {
		const e = this.lookup(group, size) ?? this.create(group, size);
		e.refs++;
		this.touch(e);
		this.evict();
		let released = false;
		return {
			url: e.url,
			release: () => {
				if (released) return;
				released = true;
				e.refs--;
				if (e.refs === 0 && e.detached) this.dispose(e);
				else this.evict();
			}
		};
	}

	/** Drop every cached size of `group` (the image changed); leased URLs go when released. */
	forget(group: string) {
		for (const e of [...(this.groups.get(group) ?? [])]) {
			this.unlink(e);
			if (e.refs === 0) this.dispose(e);
			else e.detached = true;
		}
	}

	/** Leases currently held on `group@size` (tests, debugging). */
	refs(group: string, size = 0) {
		return this.entries.get(`${group}@${size}`)?.refs ?? 0;
	}

	private lookup(group: string, size: number): Entry | undefined {
		const exact = this.entries.get(`${group}@${size}`);
		if (exact) return exact;
		let best: Entry | undefined;
		for (const e of this.groups.get(group) ?? []) if (e.size >= size && (!best || e.size < best.size)) best = e;
		return best;
	}

	private create(group: string, size: number): Entry {
		const key = `${group}@${size}`;
		const e: Entry = { key, group, size, url: Promise.resolve(null), refs: 0, detached: false };
		e.url = this.fetch(group, size);
		// A failed fetch is not cached: the next request tries again.
		e.url.catch(() => this.entries.get(key) === e && this.unlink(e));
		this.entries.set(key, e);
		let g = this.groups.get(group);
		if (!g) this.groups.set(group, (g = new Set()));
		g.add(e);
		return e;
	}

	private touch(e: Entry) {
		if (e.detached) return;
		this.entries.delete(e.key);
		this.entries.set(e.key, e);
	}

	private evict() {
		if (this.entries.size <= this.max) return;
		for (const e of this.entries.values()) {
			if (this.entries.size <= this.max) break;
			if (e.refs > 0) continue;
			this.unlink(e);
			this.dispose(e);
		}
	}

	private unlink(e: Entry) {
		this.entries.delete(e.key);
		const g = this.groups.get(e.group);
		g?.delete(e);
		if (g && !g.size) this.groups.delete(e.group);
	}

	private dispose(e: Entry) {
		e.url.then((u) => u && this.revoke(u)).catch(() => {});
	}
}
