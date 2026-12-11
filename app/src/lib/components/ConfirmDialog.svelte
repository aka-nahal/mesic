<script lang="ts">
	// The in-app confirm (see confirm.svelte.ts) on a small Sheet: an alertdialog; destructive
	// confirms start on Cancel, so Enter alone never ends anything.
	import { answer, confirmState } from '$lib/confirm.svelte';
	import Sheet from './Sheet.svelte';
	const o = $derived(confirmState.opts);
</script>

<Sheet open={confirmState.open} onclose={() => answer(false)} title={o.title} width="sm" role="alertdialog" describedby={o.message ? 'confirm-text' : undefined} initialFocus={o.danger ? '[data-cancel]' : '[data-confirm]'}>
	{#if o.message}<p id="confirm-text" class="px-6 text-body text-fg-2">{o.message}</p>{/if}
	{#snippet footer()}
		<div class="flex flex-col-reverse gap-2 desk:flex-row desk:justify-end">
			<button type="button" data-cancel onclick={() => answer(false)} class="btn btn-secondary">{o.cancel ?? 'Cancel'}</button>
			<button type="button" data-confirm onclick={() => answer(true)} class="btn {o.danger ? 'bg-bad text-white hover:brightness-110' : 'btn-primary'}">{o.confirm ?? 'OK'}</button>
		</div>
	{/snippet}
</Sheet>
