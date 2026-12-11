<script lang="ts">
	// Empty and error states: an icon in a soft accent circle, a title, a line of help, an action.
	import type { Snippet } from 'svelte';
	import Icon, { type IconName } from './Icon.svelte';
	let { icon = 'music-note', title, body, action, class: cls = '' }: { icon?: IconName; title: string; body?: string; action?: Snippet; class?: string } = $props();
</script>

<div class="flex flex-col items-center px-6 py-14 text-center {cls}">
	<span class="grid h-16 w-16 place-items-center rounded-full bg-accent-soft text-accent-strong"><Icon name={icon} size={30} /></span>
	<h2 class="mt-5 text-title-lg">{title}</h2>
	{#if body}<p class="mt-2 max-w-sm text-body text-fg-2">{body}</p>{/if}
	{#if action}<div class="mt-6">{@render action()}</div>{/if}
</div>
