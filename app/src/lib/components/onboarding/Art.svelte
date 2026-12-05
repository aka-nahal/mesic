<script lang="ts">
	// Onboarding artwork, drawn in SVG with the theme colours (no image assets).
	let { class: cls = '' }: { class?: string } = $props();
</script>

<svg viewBox="0 0 320 300" class={cls} aria-hidden="true">
	<defs>
		<linearGradient id="ob-disc" x1="0" y1="0" x2="1" y2="1">
			<stop offset="0" stop-color="var(--color-hot)" />
			<stop offset="1" stop-color="var(--color-sea)" />
		</linearGradient>
		<filter id="ob-shadow" x="-30%" y="-30%" width="160%" height="160%">
			<feDropShadow dx="0" dy="14" stdDeviation="12" flood-color="#d42a6c" flood-opacity="0.25" />
		</filter>
	</defs>
	<circle cx="160" cy="150" r="138" fill="#fff" opacity="0.6" />
	<circle cx="160" cy="150" r="112" fill="none" stroke="var(--color-tint)" stroke-width="16" />
	<circle cx="268" cy="54" r="12" fill="var(--color-peach)" />
	<circle cx="40" cy="226" r="8" fill="var(--color-logo)" />
	<circle cx="292" cy="196" r="5" fill="var(--color-hot)" />
	<!-- record -->
	<g filter="url(#ob-shadow)">
		<circle cx="160" cy="150" r="82" fill="url(#ob-disc)" />
		<g fill="none" stroke="#fff" stroke-opacity="0.18" stroke-width="2">
			<circle cx="160" cy="150" r="68" />
			<circle cx="160" cy="150" r="56" />
			<circle cx="160" cy="150" r="44" />
		</g>
		<path d="M110 112a62 62 0 0 1 46-24" stroke="#fff" stroke-opacity="0.45" stroke-width="5" stroke-linecap="round" fill="none" />
		<circle cx="160" cy="150" r="24" fill="var(--color-peach)" />
		<circle cx="160" cy="150" r="5" fill="#fff" />
	</g>
	<!-- now playing chip -->
	<g transform="translate(196 196)" filter="url(#ob-shadow)">
		<rect width="104" height="66" rx="22" fill="#fff" />
		<g fill="var(--color-primary)">
			<rect class="bar b1" x="20" y="18" width="9" height="30" rx="4.5" />
			<rect class="bar b2" x="36" y="12" width="9" height="42" rx="4.5" />
			<rect class="bar b3" x="52" y="22" width="9" height="22" rx="4.5" />
			<rect class="bar b4" x="68" y="16" width="9" height="34" rx="4.5" fill="var(--color-peach)" />
		</g>
	</g>
	<!-- note chip -->
	<g transform="translate(22 46)" filter="url(#ob-shadow)">
		<rect width="74" height="60" rx="20" fill="#fff" />
		<path d="M44 16v20.5a7.5 7.5 0 1 1-4-6.6V20l-12 3v15.5a7.5 7.5 0 1 1-4-6.6V18z" fill="var(--color-primary)" />
	</g>
</svg>

<style>
	.bar {
		transform-box: fill-box;
		transform-origin: 50% 100%;
		animation: eq 1.4s ease-in-out infinite alternate;
	}
	.b2 { animation-delay: -0.5s; }
	.b3 { animation-delay: -0.9s; }
	.b4 { animation-delay: -0.2s; }
	@keyframes eq {
		from { transform: scaleY(0.45); }
		to { transform: scaleY(1); }
	}
	@media (prefers-reduced-motion: reduce) {
		.bar { animation: none; }
	}
</style>
