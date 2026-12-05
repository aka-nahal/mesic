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

	// A caller may pick the mode (Friends → Listen together).
	$effect(() => {
		const m = ui.startGroup?.mode;
		if (m) mode = m;
	});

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
	<div class="fixed inset-0 z-40 flex items-end bg-ink/40 backdrop-blur-sm" role="presentation" onclick={(e) => e.target === e.currentTarget && (ui.startGroup = null)}>
		<div class="mx-auto max-h-[90dvh] w-full max-w-3xl overflow-y-auto rounded-t-[28px] bg-white p-4 pb-[max(1rem,env(safe-area-inset-bottom))]" role="dialog" aria-modal="true" aria-labelledby="sg-title">
			<div class="mb-1 flex items-center justify-between">
				<h2 id="sg-title" class="text-xl font-extrabold tracking-tight">Start a group session</h2>
				<button onclick={() => (ui.startGroup = null)} aria-label="Close" class="p-2"><Icon name="close" size={20} /></button>
			</div>
			<p class="mb-4 truncate text-sm text-muted">Starting with {ui.startGroup.title}</p>
			{#if group.active}
				<p class="mb-4 rounded-xl bg-warn-soft p-3 text-sm text-warn">You're already in session {group.code}. Leave it first.</p>
			{/if}
			<fieldset class="mb-4 space-y-2">
				<legend class="mb-2 text-sm font-semibold">Mode</legend>
				{#each modes as m (m.v)}
					<label class="flex cursor-pointer gap-3 rounded-2xl p-3 {mode === m.v ? 'bg-tint ring-2 ring-primary' : 'bg-mist'}">
						<input type="radio" name="mode" value={m.v} bind:group={mode} class="mt-1 accent-primary" />
						<span><span class="block font-medium">{m.label}</span><span class="block text-xs text-muted">{m.text}</span></span>
					</label>
				{/each}
			</fieldset>
			<fieldset class="mb-4 space-y-2">
				<legend class="mb-2 text-sm font-semibold">Permissions</legend>
				{#each presets as p (p.v)}
					<label class="flex cursor-pointer gap-3 rounded-2xl px-3 py-2 {preset === p.v ? 'bg-tint' : 'bg-mist'}">
						<input type="radio" name="preset" value={p.v} bind:group={preset} class="mt-1 accent-primary" />
						<span><span class="block text-sm">{p.label}</span><span class="block text-xs text-muted">{p.text}</span></span>
					</label>
				{/each}
			</fieldset>
			<p class="mb-3 text-xs text-muted">Share the invite link or QR code once it starts. You can change permissions, lock or end the session at any time.</p>
			<button onclick={start} disabled={busy || group.active} class="w-full rounded-full bg-primary py-3 font-semibold text-white disabled:opacity-50 transition-colors hover:bg-sea">{busy ? 'Starting…' : 'Start session'}</button>
		</div>
	</div>
{/if}
