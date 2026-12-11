<script lang="ts">
	// Search's "Browse" grid: the library's genres as colour tiles (2 / 4 / 6 columns), each with
	// one of its covers tipped into the corner. A tile opens /search?genre=….
	import { genreGradient, type Genre } from '$lib/genres';
	import Cover from '../Cover.svelte';

	let { genres }: { genres: Genre[] } = $props();
</script>

<ul class="grid grid-cols-2 gap-3 desk:grid-cols-4 wide:grid-cols-6">
	{#each genres as g (g.name)}
		<li>
			<a
				href="/search?genre={encodeURIComponent(g.name)}"
				class="genre press relative block h-24 overflow-hidden rounded-md p-3.5 text-white"
				style="background: {genreGradient(g.hue)}"
			>
				<span class="relative z-10 line-clamp-2 block max-w-[70%] text-[18px] leading-tight font-extrabold tracking-[-0.3px] break-words">{g.name}</span>
				<span class="absolute bottom-3 left-3.5 z-10 text-caption font-semibold text-white/80">{g.count} {g.count === 1 ? 'album' : 'albums'}</span>
				{#if g.covers[0]}
					<span class="art absolute -right-3 -bottom-2 h-[62px] w-[62px] overflow-hidden rounded-art-sm shadow-card">
						<Cover id={g.covers[0]} size={128} radius="none" class="h-full w-full" />
					</span>
				{/if}
			</a>
		</li>
	{/each}
</ul>

<style>
	.genre::after {
		content: '';
		position: absolute;
		inset: 0;
		background: linear-gradient(180deg, rgb(255 255 255 / 0.08), transparent 60%);
		pointer-events: none;
	}
	.art {
		transform: rotate(25deg);
		transition: transform var(--dur-medium) var(--ease-emphasized);
	}
	.genre:hover .art,
	.genre:focus-visible .art {
		transform: rotate(18deg) translate(-4px, -4px) scale(1.06);
	}
	@media (prefers-reduced-motion: reduce) {
		.genre:hover .art,
		.genre:focus-visible .art {
			transform: rotate(25deg);
		}
	}
</style>
