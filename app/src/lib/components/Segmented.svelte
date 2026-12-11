<script lang="ts" generics="T extends string | number">
	// Segmented radio group (short choices: theme, tiers): the .seg look.
	let {
		options,
		value,
		onchange,
		label,
		name,
		class: cls = ''
	}: { options: readonly { v: T; label: string; disabled?: boolean }[]; value: T; onchange: (v: T) => void; label: string; name: string; class?: string } = $props();
</script>

<div role="radiogroup" aria-label={label} class="seg {cls}">
	{#each options as o (o.v)}
		<label class="seg-option {o.disabled ? 'pointer-events-none opacity-40' : ''}">
			<input type="radio" {name} value={o.v} checked={value === o.v} disabled={o.disabled} onchange={() => onchange(o.v)} class="sr-only" />{o.label}
		</label>
	{/each}
</div>
