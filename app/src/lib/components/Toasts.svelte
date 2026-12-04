<script lang="ts">
	import { toasts } from '$lib/toast.svelte';
</script>

<div class="pointer-events-none fixed inset-x-0 bottom-28 z-50 flex flex-col items-center gap-2 px-4" aria-live="polite">
	{#each toasts as t (t.id)}
		<div role={t.kind === 'error' ? 'alert' : 'status'} class="rounded-full px-4 py-2 text-sm shadow-lg {t.kind === 'error' ? 'bg-red-900 text-red-100' : 'bg-neutral-100 text-neutral-900'}">{t.text}</div>
	{/each}
</div>
