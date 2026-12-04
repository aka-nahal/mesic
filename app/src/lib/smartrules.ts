// Smart playlist rules, as the server's rule compiler accepts them (crates/server/src/social/smart.rs).
export type Field = 'genre' | 'artist' | 'album' | 'title' | 'year' | 'play_count' | 'rating' | 'added_at' | 'last_played' | 'liked';
export type Op = 'eq' | 'ne' | 'contains' | 'gt' | 'lt' | 'between' | 'in_last_days' | 'not_in_last_days';
export type Kind = 'text' | 'num' | 'date' | 'bool';
export type SortKey = 'title' | 'artist' | 'album' | 'year' | 'added_at' | 'play_count' | 'last_played' | 'rating' | 'random';

export const FIELDS: { field: Field; label: string; kind: Kind }[] = [
	{ field: 'genre', label: 'Genre', kind: 'text' },
	{ field: 'artist', label: 'Artist', kind: 'text' },
	{ field: 'album', label: 'Album', kind: 'text' },
	{ field: 'title', label: 'Title', kind: 'text' },
	{ field: 'year', label: 'Year', kind: 'num' },
	{ field: 'play_count', label: 'Play count', kind: 'num' },
	{ field: 'rating', label: 'Rating', kind: 'num' },
	{ field: 'added_at', label: 'Added', kind: 'date' },
	{ field: 'last_played', label: 'Last played', kind: 'date' },
	{ field: 'liked', label: 'Liked', kind: 'bool' }
];

export const OPS: Record<Kind, { op: Op; label: string }[]> = {
	text: [{ op: 'contains', label: 'contains' }, { op: 'eq', label: 'is' }, { op: 'ne', label: 'is not' }],
	num: [{ op: 'eq', label: '=' }, { op: 'ne', label: '≠' }, { op: 'gt', label: '>' }, { op: 'lt', label: '<' }, { op: 'between', label: 'between' }],
	date: [{ op: 'in_last_days', label: 'in the last (days)' }, { op: 'not_in_last_days', label: 'not in the last (days)' }],
	bool: [{ op: 'eq', label: 'is' }]
};

export const SORTS: { key: SortKey; label: string }[] = [
	{ key: 'added_at', label: 'Date added' }, { key: 'title', label: 'Title' }, { key: 'artist', label: 'Artist' },
	{ key: 'album', label: 'Album' }, { key: 'year', label: 'Year' }, { key: 'play_count', label: 'Play count' },
	{ key: 'last_played', label: 'Last played' }, { key: 'rating', label: 'Rating' }, { key: 'random', label: 'Random' }
];

/** Editor row: values are kept as strings while editing. */
export interface RuleRow { field: Field; op: Op; value: string; value2: string }
export interface RulesForm { match: 'all' | 'any'; rows: RuleRow[]; limit: string; sort: SortKey | ''; order: 'asc' | 'desc' }

export const kindOf = (f: Field): Kind => FIELDS.find((x) => x.field === f)!.kind;
export const newRow = (field: Field = 'genre'): RuleRow => ({ field, op: OPS[kindOf(field)][0].op, value: kindOf(field) === 'bool' ? 'true' : '', value2: '' });
export const emptyForm = (): RulesForm => ({ match: 'all', rows: [newRow()], limit: '', sort: '', order: 'asc' });

const int = (s: string) => (/^-?\d+$/.test(s.trim()) ? Number(s.trim()) : NaN);

/** Form → server JSON; throws a readable message for the first invalid row. */
export function toRules(f: RulesForm): Record<string, unknown> {
	if (!f.rows.length) throw new Error('Add at least one rule');
	if (f.rows.length > 20) throw new Error('At most 20 rules');
	const rules = f.rows.map((r, i) => {
		const k = kindOf(r.field);
		const at = `Rule ${i + 1}`;
		if (!OPS[k].some((o) => o.op === r.op)) throw new Error(`${at}: pick an operator`);
		let value: unknown;
		if (k === 'text') {
			if (!r.value.trim()) throw new Error(`${at}: enter a value`);
			value = r.value.trim();
		} else if (k === 'bool') value = r.value !== 'false';
		else if (r.op === 'between') {
			const a = int(r.value), b = int(r.value2);
			if (Number.isNaN(a) || Number.isNaN(b)) throw new Error(`${at}: enter two whole numbers`);
			value = [Math.min(a, b), Math.max(a, b)];
		} else {
			const n = int(r.value);
			if (Number.isNaN(n) || (k === 'date' && n < 0)) throw new Error(`${at}: enter a whole number`);
			value = n;
		}
		return { field: r.field, op: r.op, value };
	});
	const out: Record<string, unknown> = { match: f.match, rules };
	if (f.limit.trim()) {
		const n = int(f.limit);
		if (Number.isNaN(n) || n < 1 || n > 5000) throw new Error('Limit must be 1-5000');
		out.limit = n;
	}
	if (f.sort) {
		out.sort = f.sort;
		out.order = f.order;
	}
	return out;
}

/** Server JSON → form (unknown parts are dropped). */
export function fromRules(v: unknown): RulesForm {
	const f = emptyForm();
	if (!v || typeof v !== 'object') return f;
	const o = v as Record<string, unknown>;
	f.match = o.match === 'any' ? 'any' : 'all';
	const rows = Array.isArray(o.rules) ? o.rules : [];
	f.rows = rows
		.filter((r): r is { field: Field; op: Op; value: unknown } => !!r && FIELDS.some((x) => x.field === (r as { field: string }).field))
		.map((r) => ({
			field: r.field,
			op: r.op,
			value: Array.isArray(r.value) ? String(r.value[0] ?? '') : String(r.value ?? ''),
			value2: Array.isArray(r.value) ? String(r.value[1] ?? '') : ''
		}));
	if (!f.rows.length) f.rows = [newRow()];
	if (typeof o.limit === 'number') f.limit = String(o.limit);
	if (typeof o.sort === 'string' && SORTS.some((s) => s.key === o.sort)) f.sort = o.sort as SortKey;
	f.order = o.order === 'desc' ? 'desc' : 'asc';
	return f;
}
