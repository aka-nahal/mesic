<script lang="ts">
	import { renderSVG } from 'uqr';
	// QR code for a share link (rendered locally, no network).
	let { text, size = 192 }: { text: string; size?: number } = $props();
	const svg = $derived(renderSVG(text, { ecc: 'M', border: 2, pixelSize: 1 }));
	const src = $derived(`data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`);
</script>

<img {src} width={size} height={size} alt="QR code for {text}" class="rounded-2xl bg-white" style="image-rendering: pixelated" />
