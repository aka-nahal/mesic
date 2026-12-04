<script lang="ts">
	import { goto } from '$app/navigation';
	import { group } from '$lib/group.svelte';
	import { ui } from '$lib/ui.svelte';
	import { toastError } from '$lib/toast.svelte';
	import type { GroupMode, PermissionPreset } from '$lib/types';
	import Icon from './Icon.svelte';

	let mode = $state<GroupMode>('jam');
	let preset = $state<PermissionPreset>('democratic');
	let busy = $state(false);
	const modes = [
		{ v: 'jam', label: 'Jam', text: 'One device plays out loud; everyone adds songs and controls from their phone.' },
		{ v: 'listen_together', label: 'Listen together', text: 'Everyone plays the music on their own device, in sync.' }
	] as const;
	const presets = [
		{ v: 'democratic', label: 'Democratic', text: 'Everyone adds; skips and reorders go to a vote' },
		{ v: 'party', label: 'Party', text: 'Everyone can do everything' },
		{ v: 'host_controls', label: 'Host controls', text: 'Everyone adds; only you skip and reorder' }
	] as const;

	async function start() {
		const s = ui.startGroup;
		if (!s) return;
		busy = true;
		try {
			await group.create(mode, s.trackIds, preset);
			ui.startGroup = null;
			await goto('/group');
		} catch (e) {
			toastError(e);
		} finally {
			busy = false;
		}
	}
</script>

{#if ui.startGroup}
	<div class="fixed inset-0 z-40 flex items-end bg-black/60" role="presentation" onclick={(e) => e.target === e.currentTarget && (ui.startGroup = null)}>
		<div class="mx-auto max-h-[90dvh] w-full max-w-3xl overflow-y-auto rounded-t-2xl bg-neutral-900 p-4 pb-[max(1rem,env(safe-area-inset-bottom))]" role="dialog" aria-modal="true" aria-labelledby="sg-title">
			<div class="mb-1 flex items-center justify-between">
				<h2 id="sg-title" class="text-lg font-semibold">Start a group session</h2>
				<button onclick={() => (ui.startGroup = null)} aria-label="Close" class="p-2"><Icon name="close" size={20} /></button>
			</div>
			<p class="mb-4 truncate text-sm text-neutral-400">Starting with {ui.startGroup.title}</p>
			{#if group.active}
				<p class="mb-4 rounded bg-amber-900/40 p-3 text-sm text-amber-200">You're already in session {group.code}. Leave it first.</p>
			{/if}
			<fieldset class="mb-4 space-y-2">
				<legend class="mb-2 text-sm font-semibold">Mode</legend>
				{#each modes as m (m.v)}
					<label class="flex cursor-pointer gap-3 rounded-lg p-3 {mode === m.v ? 'bg-lime-400/10 ring-1 ring-lime-400' : 'bg-neutral-800'}">
						<input type="radio" name="mode" value={m.v} bind:group={mode} class="mt-1 accent-lime-400" />
						<span><span class="block font-medium">{m.label}</span><span class="block text-xs text-neutral-400">{m.text}</span></span>
					</label>
				{/each}
			</fieldset>
			<fieldset class="mb-4 space-y-2">
				<legend class="mb-2 text-sm font-semibold">Permissions</legend>
				{#each presets as p (p.v)}
					<label class="flex cursor-pointer gap-3 rounded-lg px-3 py-2 {preset === p.v ? 'bg-neutral-700' : 'bg-neutral-800'}">
						<input type="radio" name="preset" value={p.v} bind:group={preset} class="mt-1 accent-lime-400" />
						<span><span class="block text-sm">{p.label}</span><span class="block text-xs text-neutral-400">{p.text}</span></span>
					</label>
				{/each}
			</fieldset>
			<p class="mb-3 text-xs text-neutral-500">Up to 5 people including you. You can change permissions, lock or end the session at any time.</p>
			<button onclick={start} disabled={busy || group.active} class="w-full rounded-full bg-lime-400 py-3 font-semibold text-black disabled:opacity-50">{busy ? 'Starting…' : 'Start session'}</button>
		</div>
	</div>
{/if}
