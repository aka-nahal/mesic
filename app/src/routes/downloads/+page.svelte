<script lang="ts">
	import { fmtTime } from '$lib/api';
	import { fmtBytes } from '$lib/dl';
	import { downloads } from '$lib/downloads.svelte';
	import { playback } from '$lib/playback.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Cover from '$lib/components/Cover.svelte';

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

<h1 class="h-display mt-6 mb-5 text-4xl lg:text-5xl">Downloads</h1>

{#if downloads.lockMessage}
	<div class="mb-4 rounded-xl bg-warn-soft p-3 text-warn" role="alert">
		<p>{downloads.lockMessage}</p>
		{#if st?.locked === 'checkin'}
			<button onclick={checkin} disabled={checking} class="mt-2 rounded-full bg-mist px-3 py-1 text-sm font-semibold text-pink-text transition-colors hover:bg-tint">{checking ? 'Connecting…' : 'Connect now'}</button>
		{/if}
	</div>
{/if}

{#if st}
	<p class="mb-1 text-sm text-muted">
		Storage used: {fmtBytes(st.used_bytes)}{st.settings.limit_mb ? ` of ${fmtBytes(st.settings.limit_mb * 1024 * 1024)}` : ''}
		· {st.settings.tier} quality{st.settings.wifi_only ? ' · Wi-Fi only' : ''}
	</p>
	<p class="mb-4 text-xs text-muted">
		{st.last_checkin ? `Last check-in ${new Date(st.last_checkin * 1000).toLocaleDateString()}; downloads need one every ${st.checkin_days} days.` : 'Not checked in yet.'}
		{#if st.pending_sync}· {st.pending_sync} offline change{st.pending_sync === 1 ? '' : 's'} waiting to sync{/if}
		<a href="/settings" class="text-pink-text">Settings</a>
	</p>
{/if}

{#if queue.length}
	<section class="mb-6">
		<h2 class="mb-2 text-xl font-extrabold tracking-tight">Queue</h2>
		<ul>
			{#each queue as i (i.track.id)}
				<li class="flex items-center gap-2 py-2">
					<div class="min-w-0 flex-1">
						<div class="truncate">{i.track.title}</div>
						<div class="truncate text-xs {i.state === 'failed' ? 'text-bad' : 'text-muted'}">
							{#if i.state === 'downloading'}Downloading {pct(i.track.id, i.bytes, i.total)}%
							{:else if i.state === 'failed'}Failed: {i.error}
							{:else}{i.error ? `Waiting to retry (${i.error})` : 'Waiting'}{/if}
						</div>
						{#if i.state === 'downloading'}
							<div class="mt-1 h-1 rounded-full bg-mist" role="progressbar" aria-valuenow={pct(i.track.id, i.bytes, i.total)} aria-valuemin={0} aria-valuemax={100} aria-label="Download progress for {i.track.title}">
								<div class="h-1 rounded-full bg-primary" style="width: {pct(i.track.id, i.bytes, i.total)}%"></div>
							</div>
						{/if}
					</div>
					{#if i.state === 'failed'}
						<button onclick={() => downloads.retry([i.track.id])} class="rounded-full bg-mist px-3 py-1 text-sm font-semibold text-pink-text transition-colors hover:bg-tint">Retry</button>
					{/if}
					<button onclick={() => downloads.remove([i.track.id])} aria-label="Cancel {i.track.title}" class="rounded-full p-2 text-muted transition-colors hover:bg-tint hover:text-sea"><Icon name="close" size={18} /></button>
				</li>
			{/each}
		</ul>
	</section>
{/if}

<section>
	<div class="mb-2 flex items-center justify-between">
		<h2 class="text-xl font-extrabold tracking-tight">Downloaded ({done.length})</h2>
		{#if done.length}
			<button onclick={() => playback.playTracks(doneTracks)} class="rounded-full bg-primary px-4 py-1 text-sm font-semibold text-white transition-colors hover:bg-sea">Play all</button>
		{/if}
	</div>
	<ul>
		{#each done as i, n (i.track.id)}
			<li class="flex items-center gap-2 rounded-2xl p-1.5 transition-colors hover:bg-mist">
				<button class="flex min-w-0 flex-1 items-center gap-3 rounded-xl text-left" onclick={() => playback.playTracks(doneTracks, n)} aria-label="Play {i.track.title}">
					<Cover id={i.track.cover_id} size={96} class="h-11 w-11 shrink-0 shadow-pink" />
					<div class="min-w-0">
						<div class="truncate font-semibold {playback.current?.id === i.track.id ? 'text-pink-text' : ''}">{i.track.title}</div>
						<div class="truncate text-xs text-muted">{i.track.artist} · {fmtTime(i.track.duration_ms)} · {fmtBytes(i.bytes)}{i.source === 'liked' ? ' · Liked Songs' : ''}</div>
					</div>
				</button>
				<button onclick={() => downloads.remove([i.track.id])} aria-label="Remove download {i.track.title}" class="rounded-full p-2 text-muted transition-colors hover:bg-tint hover:text-sea"><Icon name="close" size={18} /></button>
			</li>
		{:else}
			<li class="text-muted">Nothing downloaded yet. Use Download on an album, playlist or song.</li>
		{/each}
	</ul>
</section>
