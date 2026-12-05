<script lang="ts">
	import { api } from '$lib/api';
	import type { Item } from '$lib/types';
	import TrackList from '$lib/components/TrackList.svelte';
	import Cover from '$lib/components/Cover.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import PlaylistCover from '$lib/components/PlaylistCover.svelte';
	import SmartRulesEditor from '$lib/components/SmartRulesEditor.svelte';
	import { rest } from '$lib/rest';
	import { toastError } from '$lib/toast.svelte';
	import { isTauri } from '$lib/platform';

	const tabs = ['Playlists', 'Artists', 'Albums', 'Liked'] as const;
	let tab = $state<(typeof tabs)[number]>('Playlists');
	let reload = $state(0);

	async function items(t: typeof tab): Promise<Exclude<Item, { kind: 'mix' }>[]> {
		if (t === 'Artists') return (await api.artists()).map((x) => ({ ...x, kind: 'artist' as const }));
		if (t === 'Albums') return (await api.albums('newest')).map((x) => ({ ...x, kind: 'album' as const }));
		return (await api.playlists()).map((x) => ({ ...x, kind: 'playlist' as const }));
	}
	let smartName = $state('');
	let newSmart = $state(false);
	async function createSmart(rules: Record<string, unknown>) {
		try {
			await rest('POST', 'playlists', { name: smartName.trim() || 'Smart playlist', smart_rules: rules });
			newSmart = false;
			smartName = '';
			reload++;
		} catch (e) {
			toastError(e);
		}
	}
	async function newPlaylist() {
		const name = prompt('Playlist name');
		if (name) await api.createPlaylist(name).then(() => reload++);
	}
</script>

<div class="mt-6 mb-5 flex flex-wrap items-end justify-between gap-3">
	<h1 class="h-display text-4xl lg:text-5xl">Library</h1>
	<div class="flex gap-1">
		<a href="/friends" class="flex items-center gap-1 rounded-full bg-mist px-3 py-1 text-sm font-semibold text-pink-text transition-colors hover:bg-tint"><Icon name="friends" size={16} />Friends</a>
		<a href="/history" class="flex items-center gap-1 rounded-full bg-mist px-3 py-1 text-sm font-semibold text-pink-text transition-colors hover:bg-tint"><Icon name="history" size={16} />History</a>
		<a href="/wrapped" class="flex items-center gap-1 rounded-full bg-mist px-3 py-1 text-sm font-semibold text-pink-text transition-colors hover:bg-tint"><Icon name="chart" size={16} />Wrapped</a>
		{#if isTauri}<a href="/downloads" class="flex items-center gap-1 rounded-full bg-mist px-3 py-1 text-sm font-semibold text-pink-text transition-colors hover:bg-tint"><Icon name="download" size={16} /><span class="sr-only sm:not-sr-only">Downloads</span></a>{/if}
	</div>
</div>
<div class="mb-4 flex gap-2" role="tablist">
	{#each tabs as t (t)}
		<button role="tab" aria-selected={tab === t} onclick={() => (tab = t)} class="rounded-full px-3 py-1 text-sm font-semibold transition-colors {tab === t ? 'bg-primary text-white shadow-pink' : 'bg-mist text-pink-text hover:bg-tint'}">{t}</button>
	{/each}
</div>

{#if tab === 'Liked'}
	{#await api.liked() then tracks}<TrackList {tracks} />{/await}
{:else}
	{#if tab === 'Playlists'}
		<div class="mb-3 flex flex-wrap gap-2 text-sm">
			<button onclick={newPlaylist} class="rounded-full bg-primary px-4 py-1.5 font-bold text-white shadow-pink transition-colors hover:bg-sea">+ New playlist</button>
			<button onclick={() => (newSmart = !newSmart)} aria-expanded={newSmart} class="rounded-full bg-mist px-4 py-1.5 font-semibold text-pink-text transition-colors hover:bg-tint">+ New smart playlist</button>
		</div>
		{#if newSmart}
			<div class="mb-4 space-y-2">
				<label class="sr-only" for="smart-name">Name</label>
				<input id="smart-name" bind:value={smartName} placeholder="Smart playlist name" class="w-full rounded-xl bg-white px-3 py-2" />
				<SmartRulesEditor saveLabel="Create" onsave={createSmart} oncancel={() => (newSmart = false)} />
			</div>
		{/if}
	{/if}
	{#key reload}
		{#await items(tab) then list}
			<ul class="grid gap-1 sm:grid-cols-2 xl:grid-cols-3">
				{#each list as it (it.id)}
					<li>
						<a href="/{it.kind}/{it.id}" class="flex items-center gap-3 rounded-2xl p-2 transition-colors hover:bg-mist">
							{#if it.kind === 'playlist'}
								<PlaylistCover playlist={it} class="h-14 w-14 shrink-0 shadow-pink" />
							{:else}
								<Cover id={it.cover_id} size={96} class="h-14 w-14 shrink-0 shadow-pink {it.kind === 'artist' ? 'rounded-full' : ''}" />
							{/if}
							<div class="min-w-0">
								<div class="truncate font-bold">{it.kind === 'album' ? it.title : 'name' in it ? it.name : ''}</div>
								<div class="truncate text-xs text-muted">
									{it.kind === 'album' ? `${it.artist}${it.year ? ' · ' + it.year : ''}` : it.kind === 'playlist' ? `${it.track_count} songs` : it.kind === 'artist' ? `${it.album_count} ${it.album_count === 1 ? 'album' : 'albums'}` : ''}
								</div>
							</div>
						</a>
					</li>
				{/each}
			</ul>
		{:catch e}
			<p class="text-bad" role="alert">{e}</p>
		{/await}
	{/key}
{/if}
