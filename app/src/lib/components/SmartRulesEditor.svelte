<script lang="ts">
	import { emptyForm, FIELDS, fromRules, kindOf, newRow, OPS, SORTS, toRules, type Field, type RulesForm } from '$lib/smartrules';
	import Icon from './Icon.svelte';

	// Rules builder for smart playlists: field / operator / value rows, match all or any.
	let { rules = null, onsave, oncancel, saveLabel = 'Save' }: {
		rules?: unknown;
		onsave: (rules: Record<string, unknown>) => void | Promise<void>;
		oncancel?: () => void;
		saveLabel?: string;
	} = $props();

	let form = $state<RulesForm>(emptyForm());
	let error = $state('');
	let busy = $state(false);
	$effect(() => {
		form = rules ? fromRules(rules) : emptyForm();
	});

	function setField(i: number, f: Field) {
		form.rows[i] = newRow(f);
	}
	async function save() {
		error = '';
		let json: Record<string, unknown>;
		try {
			json = toRules(form);
		} catch (e) {
			error = e instanceof Error ? e.message : String(e);
			return;
		}
		busy = true;
		try {
			await onsave(json);
		} finally {
			busy = false;
		}
	}
</script>

<div class="space-y-3 rounded-card bg-white p-3 text-sm shadow-pink">
	<label class="flex items-center gap-2">Match
		<select bind:value={form.match} class="rounded-xl bg-white px-2 py-1">
			<option value="all">all rules</option>
			<option value="any">any rule</option>
		</select>
	</label>
	<ul class="space-y-2">
		{#each form.rows as r, i (i)}
			{@const kind = kindOf(r.field)}
			<li class="flex flex-wrap items-center gap-1.5">
				<select value={r.field} onchange={(e) => setField(i, e.currentTarget.value as Field)} aria-label="Field" class="rounded-xl bg-mist px-2 py-1">
					{#each FIELDS as f (f.field)}<option value={f.field}>{f.label}</option>{/each}
				</select>
				<select bind:value={r.op} aria-label="Operator" class="rounded-xl bg-white px-2 py-1">
					{#each OPS[kind] as o (o.op)}<option value={o.op}>{o.label}</option>{/each}
				</select>
				{#if kind === 'bool'}
					<select bind:value={r.value} aria-label="Value" class="rounded-xl bg-white px-2 py-1"><option value="true">yes</option><option value="false">no</option></select>
				{:else}
					<input bind:value={r.value} aria-label="Value" inputmode={kind === 'text' ? 'text' : 'numeric'} placeholder={kind === 'date' ? 'days' : kind === 'num' ? (r.field === 'rating' ? '0-5' : 'number') : 'text'} class="w-24 min-w-0 flex-1 rounded-xl bg-white px-2 py-1" />
					{#if r.op === 'between'}
						<span class="text-muted">and</span>
						<input bind:value={r.value2} aria-label="Second value" inputmode="numeric" class="w-20 rounded-xl bg-white px-2 py-1" />
					{/if}
				{/if}
				<button onclick={() => form.rows.splice(i, 1)} disabled={form.rows.length === 1} aria-label="Remove rule {i + 1}" class="p-1 text-muted disabled:opacity-30"><Icon name="close" size={18} /></button>
			</li>
		{/each}
	</ul>
	<button onclick={() => form.rows.push(newRow())} disabled={form.rows.length >= 20} class="text-pink-text disabled:opacity-40">+ Add rule</button>
	<div class="flex flex-wrap items-center gap-2">
		<label class="flex items-center gap-1">Sort
			<select bind:value={form.sort} class="rounded-xl bg-white px-2 py-1">
				<option value="">Default</option>
				{#each SORTS as s (s.key)}<option value={s.key}>{s.label}</option>{/each}
			</select>
		</label>
		{#if form.sort && form.sort !== 'random'}
			<select bind:value={form.order} aria-label="Order" class="rounded-xl bg-white px-2 py-1"><option value="asc">ascending</option><option value="desc">descending</option></select>
		{/if}
		<label class="flex items-center gap-1">Limit <input bind:value={form.limit} inputmode="numeric" placeholder="500" class="w-16 rounded-xl bg-white px-2 py-1" /></label>
	</div>
	{#if error}<p class="text-bad" role="alert">{error}</p>{/if}
	<div class="flex gap-2">
		<button onclick={save} disabled={busy} class="rounded-full bg-primary px-4 py-1.5 font-semibold text-white disabled:opacity-50 transition-colors hover:bg-sea">{saveLabel}</button>
		{#if oncancel}<button onclick={oncancel} class="rounded-full bg-mist px-4 py-1.5 font-semibold text-pink-text transition-colors hover:bg-tint">Cancel</button>{/if}
	</div>
</div>
