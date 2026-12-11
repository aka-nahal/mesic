<script lang="ts">
	// One Wrapped number: icon, value, label.
	import Icon, { type IconName } from '../Icon.svelte';
	let { icon, value, label, class: cls = '' }: { icon: IconName; value: string; label: string; class?: string } = $props();
</script>

<div class="flex flex-col justify-between gap-4 rounded-lg border border-line bg-surface p-5 {cls}">
	<span class="grid h-9 w-9 place-items-center rounded-full bg-accent-soft text-accent-strong"><Icon name={icon} size={20} /></span>
	<div>
		<p class="text-headline tabular-nums">{value}</p>
		<p class="mt-0.5 text-body-sm text-fg-2">{label}</p>
	</div>
</div>
