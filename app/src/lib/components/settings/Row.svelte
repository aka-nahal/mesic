<script lang="ts">
	// One settings row: an optional icon tile, label and hint, and the control on the right
	// (`stack` puts the control under the text, for chips and tiles).
	import type { Snippet } from 'svelte';
	import Icon, { type IconName } from '../Icon.svelte';
	let {
		label,
		hint,
		for: forId,
		icon,
		tone = 'accent',
		children,
		stack = false
	}: { label: string; hint?: string; for?: string; icon?: IconName; tone?: 'accent' | 'bad'; children?: Snippet; stack?: boolean } = $props();
</script>

<div class="flex gap-x-4 gap-y-3 px-5 py-4 {stack ? 'flex-col' : 'items-center'}">
	<div class="flex min-w-0 flex-1 items-center gap-4">
		{#if icon}
			<span class="grid h-10 w-10 shrink-0 place-items-center rounded-sm {tone === 'bad' ? 'bg-bad/14 text-bad' : 'bg-accent-soft text-accent-strong'}" aria-hidden="true"><Icon name={icon} size={22} /></span>
		{/if}
		<div class="min-w-0 flex-1">
			{#if forId}<label for={forId} class="block text-body-strong text-fg">{label}</label>{:else}<span class="block text-body-strong text-fg">{label}</span>{/if}
			{#if hint}<span class="mt-0.5 block text-body-sm text-fg-2">{hint}</span>{/if}
		</div>
	</div>
	{#if children}
		<div class="{stack ? '' : 'shrink-0'} flex items-center">{@render children()}</div>
	{/if}
</div>
