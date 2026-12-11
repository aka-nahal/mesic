<script lang="ts">
	import { emptyForm, FIELDS, fromRules, kindOf, newRow, OPS, SORTS, toRules, type Field, type RulesForm } from '$lib/smartrules';
	import Icon from './Icon.svelte';

	// Rules builder for smart playlists: field / operator / value rows, match all or any, sort and
	// limit. Plain content (no card of its own): it sits in a Sheet or a page section.
	let {
		rules = null,
		onsave,
		oncancel,
		saveLabel = 'Save',
		class: cls = ''
	}: {
		rules?: unknown;
		onsave: (rules: Record<string, unknown>) => void | Promise<void>;
		oncancel?: () => void;
		saveLabel?: string;
		class?: string;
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
	const sel = 'field h-10 py-0 pr-8 pl-3 text-[14px] pointer-coarse:text-[16px] font-semibold';
</script>

<div class="flex flex-col gap-4 {cls}">
	<p class="flex flex-wrap items-center gap-2 text-body">
		Include songs that match
		<select bind:value={form.match} aria-label="Match" class={sel}>
			<option value="all">all</option>
			<option value="any">any</option>
		</select>
		of these rules
	</p>
	<ol class="flex flex-col gap-2">
		{#each form.rows as r, i (i)}
			{@const kind = kindOf(r.field)}
			<li class="flex flex-wrap items-center gap-2 rounded-md border border-line bg-fg/[0.03] p-2.5">
				<select value={r.field} onchange={(e) => setField(i, e.currentTarget.value as Field)} aria-label="Field" class="{sel} min-w-28">
					{#each FIELDS as f (f.field)}<option value={f.field}>{f.label}</option>{/each}
				</select>
				<select bind:value={r.op} aria-label="Operator" class="{sel} min-w-20">
					{#each OPS[kind] as o (o.op)}<option value={o.op}>{o.label}</option>{/each}
				</select>
				{#if kind === 'bool'}
					<select bind:value={r.value} aria-label="Value" class={sel}><option value="true">yes</option><option value="false">no</option></select>
				{:else}
					<input bind:value={r.value} aria-label="Value" inputmode={kind === 'text' ? 'text' : 'numeric'} placeholder={kind === 'date' ? 'Days' : kind === 'num' ? (r.field === 'rating' ? '0–5' : 'Number') : 'Text'} class="field h-10 w-24 min-w-0 flex-1 py-0 text-[14px] pointer-coarse:text-[16px]" />
					{#if r.op === 'between'}
						<span class="text-body-sm text-fg-2">and</span>
						<input bind:value={r.value2} aria-label="Second value" inputmode="numeric" placeholder="Number" class="field h-10 w-24 py-0 text-[14px] pointer-coarse:text-[16px]" />
					{/if}
				{/if}
				<button type="button" onclick={() => form.rows.splice(i, 1)} disabled={form.rows.length === 1} aria-label="Remove rule {i + 1}" class="icon-btn icon-btn-sm ml-auto"><Icon name="close" size={18} /></button>
			</li>
		{/each}
	</ol>
	<div>
		<button type="button" onclick={() => form.rows.push(newRow())} disabled={form.rows.length >= 20} class="btn btn-ghost h-9 px-4"><Icon name="add" size={18} />Add rule</button>
	</div>
	<div class="flex flex-wrap items-center gap-x-4 gap-y-2 border-t border-line pt-4">
		<label class="flex items-center gap-2 text-label text-fg-2">Sort by
			<select bind:value={form.sort} class={sel}>
				<option value="">Default</option>
				{#each SORTS as s (s.key)}<option value={s.key}>{s.label}</option>{/each}
			</select>
		</label>
		{#if form.sort && form.sort !== 'random'}
			<select bind:value={form.order} aria-label="Order" class={sel}><option value="asc">Ascending</option><option value="desc">Descending</option></select>
		{/if}
		<label class="flex items-center gap-2 text-label text-fg-2">Limit <input bind:value={form.limit} inputmode="numeric" placeholder="500" class="field h-10 w-20 py-0 text-[14px] pointer-coarse:text-[16px]" /></label>
	</div>
	{#if error}<p class="flex items-center gap-2 text-body-sm text-bad" role="alert"><Icon name="error" size={18} />{error}</p>{/if}
	<div class="flex justify-end gap-2">
		{#if oncancel}<button type="button" onclick={oncancel} class="btn btn-secondary">Cancel</button>{/if}
		<button type="button" onclick={save} disabled={busy} class="btn btn-primary">{saveLabel}</button>
	</div>
</div>
