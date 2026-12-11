<script lang="ts">
	// "Now playing" equalizer: three accent bars bouncing (still at 60 % when paused or with reduced motion).
	let { playing = true, size = 14, class: cls = '' }: { playing?: boolean; size?: number; class?: string } = $props();
</script>

<span class="eq shell-anim inline-flex items-end gap-[2px] {cls}" style="height: {size}px" aria-hidden="true">
	{#each [0, 1, 2] as b (b)}<span class="bar w-[3px] rounded-full bg-accent {playing ? '' : 'paused'}" style="animation-delay: {b * -0.35}s"></span>{/each}
</span>

<style>
	.bar {
		height: 100%;
		transform-origin: bottom;
		animation: eq 0.9s ease-in-out infinite alternate;
	}
	.bar.paused {
		animation: none;
		transform: scaleY(0.6);
	}
	@keyframes eq {
		from {
			transform: scaleY(0.25);
		}
		to {
			transform: scaleY(1);
		}
	}
	@media (prefers-reduced-motion: reduce) {
		.bar {
			animation: none;
			transform: scaleY(0.6);
		}
	}
</style>
