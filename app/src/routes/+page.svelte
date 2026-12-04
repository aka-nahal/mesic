<script lang="ts">
	import { api } from '$lib/api';
	import Tiles from '$lib/components/Tiles.svelte';
</script>

<h1 class="my-4 text-2xl font-bold">Home</h1>
{#await api.home()}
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
{:catch e}
	<p class="text-red-400" role="alert">{e}</p>
{/await}
