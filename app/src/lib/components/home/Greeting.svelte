<script lang="ts">
	// Home's header: the date and a greeting for the time of day, over a soft glow in the day's
	// colours that bleeds to the edges of the page. Phones get the settings avatar.
	import { dayPart, GLOW, greeting, homeDate } from '$lib/greeting';
	import { session } from '$lib/session.svelte';
	import { theme } from '$lib/theme.svelte';
	import { ui } from '$lib/ui.svelte';
	import Avatar from '../Avatar.svelte';

	const now = new Date();
	const [a, b] = GLOW[dayPart(now)];
	const alpha = $derived(theme.mode === 'dark' ? 30 : 20);
</script>

<header class="relative">
	<div
		class="pointer-events-none absolute -top-24 h-[340px] {ui.wide ? '-inset-x-8' : '-inset-x-4'}"
		style="background: radial-gradient(60% 75% at 8% 0%, color-mix(in srgb, {a} {alpha}%, transparent), transparent 70%), radial-gradient(45% 65% at 92% 0%, color-mix(in srgb, {b} {alpha - 6}%, transparent), transparent 70%)"
		aria-hidden="true"
	></div>
	<div class="relative flex items-end gap-4 {ui.wide ? 'pt-10 pb-6' : 'pt-6 pb-5'}">
		<div class="min-w-0 flex-1">
			<p class="eyebrow">{homeDate(now)}</p>
			<h1 class="mt-1.5 line-clamp-2 break-words {ui.wide ? 'text-headline-lg' : 'text-headline'}">{greeting(now, session.user?.username)}</h1>
		</div>
		{#if !ui.wide && session.user}
			<a href="/settings" class="press shrink-0 self-start rounded-full" aria-label="Settings"><Avatar name={session.user.username} size={36} /></a>
		{/if}
	</div>
</header>
