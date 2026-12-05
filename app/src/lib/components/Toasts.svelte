<script lang="ts">
	import { toasts } from '$lib/toast.svelte';
</script>

<div class="pointer-events-none fixed inset-x-0 z-50 flex flex-col items-center gap-2 px-4" style="bottom: calc(var(--dock-h, 0px) + 1rem)" aria-live="polite">
	{#each toasts as t (t.id)}
		<div role={t.kind === 'error' ? 'alert' : 'status'} class="rounded-full px-4 py-2 text-sm font-semibold shadow-pink-lg {t.kind === 'error' ? 'bg-bad text-white' : 'bg-ink text-white'}">{t.text}</div>
	{/each}
</div>
