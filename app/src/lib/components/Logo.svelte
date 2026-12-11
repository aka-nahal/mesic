<script lang="ts">
	// The Mesic mark (three rounded bars, pink gradient) with the optional wordmark: the app's MesicLogo.
	let { size = 26, wordmark = false, class: cls = '' }: { size?: number; wordmark?: boolean; class?: string } = $props();
	const uid = `logo-${Math.random().toString(36).slice(2, 8)}`;
	// Bars as fractions of the square: x centre, top, bottom; width .19, fully rounded.
	const bars = [
		[0.24, 0.28, 0.72],
		[0.5, 0.12, 0.88],
		[0.76, 0.34, 0.66]
	] as const;
	const w = 0.19;
</script>

<span class="inline-flex items-center {cls}" style="gap: {Math.round(size * 0.3)}px">
	<svg width={size} height={size} viewBox="0 0 100 100" aria-hidden="true" class="shrink-0">
		<defs>
			<linearGradient id={uid} x1="0" y1="0" x2="0" y2="1">
				<stop offset="0" stop-color="#e25f91" />
				<stop offset="1" stop-color="#d42a6c" />
			</linearGradient>
		</defs>
		{#each bars as [x, t, b] (x)}
			<rect x={(x - w / 2) * 100} y={t * 100} width={w * 100} height={(b - t) * 100} rx={(w / 2) * 100} fill="url(#{uid})" />
		{/each}
	</svg>
	{#if wordmark}
		<span class="font-black text-fg" style="font-size: {size * 0.78}px; letter-spacing: -0.04em; line-height: 1">Mesic</span>
	{/if}
</span>
