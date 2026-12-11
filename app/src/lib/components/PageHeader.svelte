<script lang="ts">
	// Page title row: overline, title, actions; on phones an avatar button to Settings (`avatar`).
	import type { Snippet } from 'svelte';
	import { session } from '$lib/session.svelte';
	import { ui } from '$lib/ui.svelte';
	import Avatar from './Avatar.svelte';
	let {
		title,
		overline,
		caption,
		actions,
		avatar = false,
		class: cls = ''
	}: { title: string; overline?: string; caption?: string; actions?: Snippet; avatar?: boolean; class?: string } = $props();
</script>

<header class="flex items-end gap-4 pb-6 {ui.wide ? 'pt-8' : 'pt-6'} {cls}">
	<div class="min-w-0 flex-1">
		{#if overline}<p class="eyebrow mb-2">{overline}</p>{/if}
		<h1 class="truncate {ui.wide ? 'text-headline-lg' : 'text-headline'}">{title}</h1>
		{#if caption}<p class="mt-2 text-body text-fg-2">{caption}</p>{/if}
	</div>
	{#if actions}<div class="flex shrink-0 items-center gap-2">{@render actions()}</div>{/if}
	{#if avatar && !ui.wide && session.user}
		<a href="/settings" class="hit press shrink-0 rounded-full" aria-label="Settings"><Avatar name={session.user.username} size={36} /></a>
	{/if}
</header>
