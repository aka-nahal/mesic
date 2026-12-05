<script lang="ts">
	import { api } from '$lib/api';
	import { madeForYou } from '$lib/discovery';
	import Tiles from '$lib/components/Tiles.svelte';
	import FriendActivity from '$lib/components/FriendActivity.svelte';
	import type { Item } from '$lib/types';
	import { isTauri } from '$lib/platform';

	// "Made for you" comes from /mixes unless the home feed already has a mix section.
	const feed = Promise.all([api.home(), madeForYou().catch(() => [])]).then(([sections, mixes]) => {
		const hasMixes = sections.some((s) => s.items.some((i) => i.kind === 'mix'));
		const made = { id: 'made-for-you', title: 'Made for you', items: mixes.map((m) => ({ ...m, kind: 'mix' as const })) as Item[] };
		if (hasMixes || !made.items.length) return sections;
		const at = Math.min(2, sections.length);
		return [...sections.slice(0, at), made, ...sections.slice(at)];
	});
</script>

<div class="my-4 flex items-center justify-between">
	<h1 class="text-2xl font-bold">Home</h1>
	{#if isTauri}<a href="/group" class="rounded-full bg-neutral-800 px-3 py-1 text-sm">Join a session</a>{/if}
</div>
{#await feed}
	<p class="text-neutral-400">Loading…</p>
{:then sections}
	{#each sections as s (s.id)}
		{#if s.items.length}
			<section class="mb-6">
				<h2 class="mb-2 text-lg font-semibold">{s.title}</h2>
				<Tiles items={s.items} />
			</section>
		{/if}
	{:else}
		<p class="text-neutral-400">Nothing here yet.</p>
	{/each}
	<FriendActivity />
{:catch e}
	<p class="text-red-400" role="alert">{e}</p>
{/await}
