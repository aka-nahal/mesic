<script lang="ts">
	import { fmtTime } from '$lib/api';
	import { fmtBytes } from '$lib/dl';
	import { downloads } from '$lib/downloads.svelte';
	import { playback } from '$lib/playback.svelte';
	import Icon from '$lib/components/Icon.svelte';

	const queue = $derived(downloads.items.filter((i) => i.state !== 'done'));
	const done = $derived(downloads.items.filter((i) => i.state === 'done'));
	const doneTracks = $derived(done.map((i) => i.track));
	const st = $derived(downloads.status);
	let checking = $state(false);

	function pct(id: number, bytes: number, total: number | null) {
		const p = downloads.progress[id];
		const b = Math.max(p?.bytes ?? 0, bytes), t = p?.total ?? total;
		return t ? Math.min(100, Math.round((b / t) * 100)) : 0;
	}
	async function checkin() {
		checking = true;
		await downloads.checkin().catch(() => {});
		checking = false;
	}
	$effect(() => void downloads.refresh());
</script>

<h1 class="my-4 text-2xl font-bold">Downloads</h1>

{#if downloads.lockMessage}
	<div class="mb-4 rounded bg-amber-900/40 p-3 text-amber-200" role="alert">
		<p>{downloads.lockMessage}</p>
		{#if st?.locked === 'checkin'}
			<button onclick={checkin} disabled={checking} class="mt-2 rounded-full bg-neutral-800 px-3 py-1 text-sm">{checking ? 'Connecting…' : 'Connect now'}</button>
		{/if}
	</div>
{/if}

{#if st}
	<p class="mb-1 text-sm text-neutral-400">
		Storage used: {fmtBytes(st.used_bytes)}{st.settings.limit_mb ? ` of ${fmtBytes(st.settings.limit_mb * 1024 * 1024)}` : ''}
		· {st.settings.tier} quality{st.settings.wifi_only ? ' · Wi-Fi only' : ''}
	</p>
	<p class="mb-4 text-xs text-neutral-500">
		{st.last_checkin ? `Last check-in ${new Date(st.last_checkin * 1000).toLocaleDateString()}; downloads need one every ${st.checkin_days} days.` : 'Not checked in yet.'}
		{#if st.pending_sync}· {st.pending_sync} offline change{st.pending_sync === 1 ? '' : 's'} waiting to sync{/if}
		<a href="/settings" class="text-lime-400">Settings</a>
	</p>
{/if}

{#if queue.length}
	<section class="mb-6">
		<h2 class="mb-2 font-semibold">Queue</h2>
		<ul>
			{#each queue as i (i.track.id)}
				<li class="flex items-center gap-2 py-2">
					<div class="min-w-0 flex-1">
						<div class="truncate">{i.track.title}</div>
						<div class="truncate text-xs {i.state === 'failed' ? 'text-red-400' : 'text-neutral-400'}">
							{#if i.state === 'downloading'}Downloading {pct(i.track.id, i.bytes, i.total)}%
							{:else if i.state === 'failed'}Failed: {i.error}
							{:else}{i.error ? `Waiting to retry (${i.error})` : 'Waiting'}{/if}
						</div>
						{#if i.state === 'downloading'}
							<div class="mt-1 h-1 rounded bg-neutral-800" role="progressbar" aria-valuenow={pct(i.track.id, i.bytes, i.total)} aria-valuemin={0} aria-valuemax={100} aria-label="Download progress for {i.track.title}">
								<div class="h-1 rounded bg-lime-400" style="width: {pct(i.track.id, i.bytes, i.total)}%"></div>
							</div>
						{/if}
					</div>
					{#if i.state === 'failed'}
						<button onclick={() => downloads.retry([i.track.id])} class="rounded-full bg-neutral-800 px-3 py-1 text-sm">Retry</button>
					{/if}
					<button onclick={() => downloads.remove([i.track.id])} aria-label="Cancel {i.track.title}" class="p-2 text-neutral-400"><Icon name="close" size={18} /></button>
				</li>
			{/each}
		</ul>
	</section>
{/if}

<section>
	<div class="mb-2 flex items-center justify-between">
		<h2 class="font-semibold">Downloaded ({done.length})</h2>
		{#if done.length}
			<button onclick={() => playback.playTracks(doneTracks)} class="rounded-full bg-lime-400 px-4 py-1 text-sm font-semibold text-black">Play all</button>
		{/if}
	</div>
	<ul>
		{#each done as i, n (i.track.id)}
			<li class="flex items-center gap-2 py-2">
				<button class="min-w-0 flex-1 text-left" onclick={() => playback.playTracks(doneTracks, n)} aria-label="Play {i.track.title}">
					<div class="truncate {playback.current?.id === i.track.id ? 'text-lime-400' : ''}">{i.track.title}</div>
					<div class="truncate text-xs text-neutral-400">{i.track.artist} · {fmtTime(i.track.duration_ms)} · {fmtBytes(i.bytes)}{i.source === 'liked' ? ' · Liked Songs' : ''}</div>
				</button>
				<button onclick={() => downloads.remove([i.track.id])} aria-label="Remove download {i.track.title}" class="p-2 text-neutral-400"><Icon name="close" size={18} /></button>
			</li>
		{:else}
			<li class="text-neutral-400">Nothing downloaded yet. Use Download on an album, playlist or song.</li>
		{/each}
	</ul>
</section>
