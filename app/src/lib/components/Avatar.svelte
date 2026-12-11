<script lang="ts">
	// A person's initial in a circle, with a stable tone per name (lib/friends.ts AVATAR_TONES).
	import { tintFor } from '$lib/friends';
	let { name, size = 40, class: cls = '' }: { name: string; size?: number; class?: string } = $props();
</script>

<span
	class="inline-grid shrink-0 place-items-center rounded-full font-extrabold uppercase select-none {tintFor(name)} {cls}"
	style="width: {size}px; height: {size}px; font-size: {Math.round(size * 0.42)}px"
	aria-hidden="true">{name.trim().slice(0, 1) || '?'}</span
>
