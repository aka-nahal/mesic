<script lang="ts" generics="T extends string | number">
	// Pill-shaped radio group (streaming quality and similar short choices).
	let { options, value, onchange, label, name }: { options: readonly { v: T; label: string }[]; value: T; onchange: (v: T) => void; label: string; name: string } = $props();
</script>

<div role="radiogroup" aria-label={label} class="inline-flex flex-wrap gap-1 rounded-full bg-mist p-1">
	{#each options as o (o.v)}
		<label class="cursor-pointer rounded-full px-3 py-1.5 text-sm font-bold capitalize transition-colors has-[:focus-visible]:outline-3 has-[:focus-visible]:outline-primary {value === o.v ? 'bg-primary text-white shadow-pink' : 'text-pink-text hover:bg-tint hover:text-sea'}">
			<input type="radio" {name} value={o.v} checked={value === o.v} onchange={() => onchange(o.v)} class="sr-only" />{o.label}
		</label>
	{/each}
</div>
