<script lang="ts">
	import { connect } from '$lib/connect.svelte';
	import { group } from '$lib/group.svelte';
	import { playback } from '$lib/playback.svelte';
	import { settings } from '$lib/settings.svelte';
	import { ui } from '$lib/ui.svelte';
	import { ws } from '$lib/ws.svelte';
	import Icon from './Icon.svelte';

	const activeId = $derived(connect.isRemote ? connect.activeId : ws.deviceId);
	const others = $derived(ws.devices.filter((d) => d.id !== ws.deviceId));
	const volume = $derived(connect.isRemote ? (connect.state?.volume ?? 1) : settings.volume);

	function pick(id: string) {
		if (id !== activeId) void connect.transferTo(id);
		ui.devicePicker = false;
	}
	function setVolume(v: number) {
		if (connect.isRemote) connect.setRemoteVolume(v);
		else void playback.setVolume(v);
	}
</script>

{#if ui.devicePicker}
	<div class="fixed inset-0 z-40 flex items-end bg-black/60" role="presentation" onclick={(e) => e.target === e.currentTarget && (ui.devicePicker = false)}>
		<div class="mx-auto w-full max-w-3xl rounded-t-2xl bg-neutral-900 p-4 pb-[max(1rem,env(safe-area-inset-bottom))]" role="dialog" aria-modal="true" aria-label="Connect to a device">
			<div class="mb-3 flex items-center justify-between">
				<h2 class="text-lg font-semibold">Connect to a device</h2>
				<button onclick={() => (ui.devicePicker = false)} aria-label="Close" class="p-2"><Icon name="close" size={20} /></button>
			</div>
			{#if group.active}
				<p class="mb-3 rounded bg-neutral-800 p-3 text-sm text-neutral-300">You're in a group session; devices can't be switched until you leave it.</p>
			{:else if !ws.connected}
				<p class="mb-3 rounded bg-neutral-800 p-3 text-sm text-neutral-300">Not connected to the server right now.</p>
			{/if}
			<ul class="space-y-1">
				<li>
					<button disabled={group.active} onclick={() => pick(ws.deviceId)} class="flex w-full items-center gap-3 rounded px-2 py-3 text-left hover:bg-neutral-800 disabled:opacity-50 {activeId === ws.deviceId ? 'text-lime-400' : ''}">
						<Icon name="devices" />
						<span class="flex-1"><span class="block">This device</span>{#if activeId === ws.deviceId && playback.current}<span class="block text-xs text-neutral-400">Playing here</span>{/if}</span>
						{#if activeId === ws.deviceId}<Icon name="check" size={20} />{/if}
					</button>
				</li>
				{#each others as d (d.id)}
					<li>
						<button disabled={group.active || !ws.connected} onclick={() => pick(d.id)} class="flex w-full items-center gap-3 rounded px-2 py-3 text-left hover:bg-neutral-800 disabled:opacity-50 {d.id === activeId ? 'text-lime-400' : ''}">
							<Icon name="devices" />
							<span class="flex-1"><span class="block">{d.name}</span><span class="block text-xs text-neutral-400">{d.platform}{d.id === activeId ? ' · playing' : ''}</span></span>
							{#if d.id === activeId}<Icon name="check" size={20} />{/if}
						</button>
					</li>
				{:else}
					<li class="px-2 py-3 text-sm text-neutral-400">No other devices online. Open Mesic on another device signed in to this account.</li>
				{/each}
			</ul>
			{#if !group.active}
				<label class="mt-4 flex items-center gap-3 text-sm">Volume{connect.isRemote ? ` on ${connect.activeDevice?.name ?? 'device'}` : ''}
					<input type="range" min="0" max="1" step="0.01" value={volume} onchange={(e) => setVolume(Number(e.currentTarget.value))} class="flex-1 accent-lime-400" />
				</label>
			{/if}
		</div>
	</div>
{/if}
