<script lang="ts">
	// Decorative artwork for the first-run screens: the Mesic bars, large, with soft glows behind
	// and a few rising "level" bars around them. Drawn in SVG; gently breathes unless motion is reduced.
	let { class: cls = '' }: { class?: string } = $props();
	const uid = `ob-${Math.random().toString(36).slice(2, 7)}`;
	// The logo's three bars (x centre, top, bottom as fractions of 200) and smaller echoes beside them.
	const bars = [
		[48, 56, 144],
		[100, 24, 176],
		[152, 68, 132]
	] as const;
	const echoes = [
		[6, 92, 108, 0.3],
		[22, 78, 122, 0.45],
		[178, 84, 116, 0.45],
		[194, 94, 106, 0.3]
	] as const;
	const w = 30;
</script>

<svg viewBox="-20 -20 240 240" class="art {cls}" aria-hidden="true">
	<defs>
		<linearGradient id="{uid}-bar" x1="0" y1="0" x2="0.4" y2="1">
			<stop offset="0" stop-color="#ff6a8e" />
			<stop offset="0.55" stop-color="#d42a6c" />
			<stop offset="1" stop-color="#6b2bd9" />
		</linearGradient>
		<radialGradient id="{uid}-glow-a">
			<stop offset="0" stop-color="#d42a6c" stop-opacity="0.55" />
			<stop offset="1" stop-color="#d42a6c" stop-opacity="0" />
		</radialGradient>
		<radialGradient id="{uid}-glow-b">
			<stop offset="0" stop-color="#6b2bd9" stop-opacity="0.5" />
			<stop offset="1" stop-color="#6b2bd9" stop-opacity="0" />
		</radialGradient>
		<filter id="{uid}-soft" x="-50%" y="-50%" width="200%" height="200%">
			<feGaussianBlur stdDeviation="6" />
		</filter>
	</defs>
	<circle class="glow a" cx="70" cy="80" r="110" fill="url(#{uid}-glow-a)" />
	<circle class="glow b" cx="140" cy="130" r="100" fill="url(#{uid}-glow-b)" />
	{#each echoes as [x, t, b, o] (x)}
		<rect x={x - 5} y={t} width="10" height={b - t} rx="5" fill="url(#{uid}-bar)" opacity={o} />
	{/each}
	<g filter="url(#{uid}-soft)" opacity="0.6">
		{#each bars as [x, t, b] (x)}
			<rect x={x - w / 2} y={t + 10} width={w} height={b - t} rx={w / 2} fill="#d42a6c" />
		{/each}
	</g>
	{#each bars as [x, t, b], i (x)}
		<rect class="bar" style="animation-delay: {i * -0.9}s" x={x - w / 2} y={t} width={w} height={b - t} rx={w / 2} fill="url(#{uid}-bar)" />
	{/each}
</svg>

<style>
	.art {
		overflow: visible;
	}
	.bar {
		transform-box: fill-box;
		transform-origin: 50% 50%;
		animation: breathe 3.6s ease-in-out infinite;
	}
	.glow {
		transform-box: fill-box;
		transform-origin: 50% 50%;
		animation: m-drift-a 14s ease-in-out infinite;
	}
	.glow.b {
		animation-name: m-drift-b;
	}
	@keyframes breathe {
		50% {
			transform: scaleY(0.9);
		}
	}
	@media (prefers-reduced-motion: reduce) {
		.bar,
		.glow {
			animation: none;
		}
	}
</style>
