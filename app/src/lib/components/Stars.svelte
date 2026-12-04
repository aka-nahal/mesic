<script lang="ts">
	import { getRating, setRating } from '$lib/social';
	import { toastError } from '$lib/toast.svelte';
	import Icon from './Icon.svelte';
	// 1-5 star rating of a track; tapping the current rating clears it.
	let { trackId }: { trackId: number } = $props();
	let rating = $state(0);
	$effect(() => {
		const id = trackId;
		rating = 0;
		getRating(id).then((r) => id === trackId && (rating = r)).catch(() => {});
	});
	async function rate(n: number) {
		const old = rating;
		rating = n === rating ? 0 : n;
		await setRating(trackId, rating).catch((e) => {
			rating = old;
			toastError(e);
		});
	}
</script>

<div class="flex" role="radiogroup" aria-label="Rating">
	{#each [1, 2, 3, 4, 5] as n (n)}
		<button role="radio" aria-checked={rating === n} aria-label="{n} star{n > 1 ? 's' : ''}" onclick={() => rate(n)} class="p-0.5 {n <= rating ? 'text-amber-300' : 'text-white/25'}"><Icon name="star" size={20} /></button>
	{/each}
</div>
