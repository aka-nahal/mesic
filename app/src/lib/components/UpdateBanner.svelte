<script lang="ts">
	// "Update available" strip and the dialog with release notes and download progress.
	import Icon from './Icon.svelte';
	import { installUpdate, openApk, updates } from '$lib/updates.svelte';

	let open = $state(false);
	const a = $derived(updates.available);
</script>

{#if a && !updates.dismissed}
	<div class="flex items-center gap-2 rounded-2xl border border-line bg-white/95 px-3 py-2 text-sm shadow-pink backdrop-blur" role="status">
		<button onclick={() => (open = true)} class="min-w-0 flex-1 truncate text-left">Update <b>v{a.version}</b> available</button>
		<button onclick={() => (open = true)} class="rounded-full bg-primary px-3 py-1 font-semibold text-white transition-colors hover:bg-sea">View</button>
		<button onclick={() => (updates.dismissed = true)} aria-label="Dismiss" class="p-1 text-muted"><Icon name="close" size={18} /></button>
	</div>
{/if}

{#if open && a}
	<div class="fixed inset-0 z-50 flex items-end justify-center bg-ink/40 backdrop-blur-sm p-4 sm:items-center" role="presentation" onclick={(e) => e.target === e.currentTarget && updates.progress === null && (open = false)}>
		<div role="dialog" aria-modal="true" aria-labelledby="upd-h" class="w-full max-w-md rounded-[28px] bg-white p-5 shadow-pink-lg">
			<h2 id="upd-h" class="text-xl font-extrabold tracking-tight">Mesic v{a.version}</h2>
			<p class="text-sm text-muted">You have v{updates.current}.</p>
			{#if a.notes}<pre class="mt-3 max-h-60 overflow-y-auto whitespace-pre-wrap font-sans text-sm text-muted">{a.notes}</pre>{/if}
			{#if updates.progress !== null}
				<div class="mt-4 h-2 overflow-hidden rounded-full bg-mist" role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round(updates.progress * 100)}>
					<div class="h-full bg-primary transition-all" style="width: {updates.progress * 100}%"></div>
				</div>
				<p class="mt-1 text-xs text-muted">{updates.progress < 1 ? `Downloading… ${Math.round(updates.progress * 100)}%` : 'Installing, Mesic will restart'}</p>
			{/if}
			{#if updates.error}<p class="mt-3 text-sm text-bad">{updates.error}</p>{/if}
			<div class="mt-4 flex justify-end gap-2">
				<button onclick={() => (open = false)} disabled={updates.progress !== null} class="rounded-full bg-mist px-4 py-2 disabled:opacity-50 font-semibold text-pink-text transition-colors hover:bg-tint">Later</button>
				{#if a.kind === 'android'}
					<button onclick={() => openApk()} class="rounded-full bg-primary px-4 py-2 font-semibold text-white transition-colors hover:bg-sea">Download APK</button>
				{:else}
					<button onclick={() => installUpdate()} disabled={updates.progress !== null} class="rounded-full bg-primary px-4 py-2 font-semibold text-white disabled:opacity-50 transition-colors hover:bg-sea">Download and install</button>
				{/if}
			</div>
		</div>
	</div>
{/if}
