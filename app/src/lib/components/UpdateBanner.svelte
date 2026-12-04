<script lang="ts">
	// "Update available" strip and the dialog with release notes and download progress.
	import Icon from './Icon.svelte';
	import { installUpdate, openApk, updates } from '$lib/updates.svelte';

	let open = $state(false);
	const a = $derived(updates.available);
</script>

{#if a && !updates.dismissed}
	<div class="flex items-center gap-2 bg-lime-400/10 px-3 py-2 text-sm" role="status">
		<button onclick={() => (open = true)} class="min-w-0 flex-1 truncate text-left">Update <b>v{a.version}</b> available</button>
		<button onclick={() => (open = true)} class="rounded-full bg-lime-400 px-3 py-1 font-semibold text-black">View</button>
		<button onclick={() => (updates.dismissed = true)} aria-label="Dismiss" class="p-1 text-neutral-400"><Icon name="close" size={18} /></button>
	</div>
{/if}

{#if open && a}
	<div class="fixed inset-0 z-50 flex items-end justify-center bg-black/60 p-4 sm:items-center" role="presentation" onclick={(e) => e.target === e.currentTarget && updates.progress === null && (open = false)}>
		<div role="dialog" aria-modal="true" aria-labelledby="upd-h" class="w-full max-w-md rounded-2xl bg-neutral-900 p-5">
			<h2 id="upd-h" class="text-lg font-bold">Mesic v{a.version}</h2>
			<p class="text-sm text-neutral-400">You have v{updates.current}.</p>
			{#if a.notes}<pre class="mt-3 max-h-60 overflow-y-auto whitespace-pre-wrap font-sans text-sm text-neutral-300">{a.notes}</pre>{/if}
			{#if updates.progress !== null}
				<div class="mt-4 h-2 overflow-hidden rounded-full bg-neutral-800" role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round(updates.progress * 100)}>
					<div class="h-full bg-lime-400 transition-all" style="width: {updates.progress * 100}%"></div>
				</div>
				<p class="mt-1 text-xs text-neutral-400">{updates.progress < 1 ? `Downloading… ${Math.round(updates.progress * 100)}%` : 'Installing, Mesic will restart'}</p>
			{/if}
			{#if updates.error}<p class="mt-3 text-sm text-red-400">{updates.error}</p>{/if}
			<div class="mt-4 flex justify-end gap-2">
				<button onclick={() => (open = false)} disabled={updates.progress !== null} class="rounded-full bg-neutral-800 px-4 py-2 disabled:opacity-50">Later</button>
				{#if a.kind === 'android'}
					<button onclick={() => openApk()} class="rounded-full bg-lime-400 px-4 py-2 font-semibold text-black">Download APK</button>
				{:else}
					<button onclick={() => installUpdate()} disabled={updates.progress !== null} class="rounded-full bg-lime-400 px-4 py-2 font-semibold text-black disabled:opacity-50">Download and install</button>
				{/if}
			</div>
		</div>
	</div>
{/if}
