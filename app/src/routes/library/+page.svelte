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

<div class="my-4 flex items-center justify-between gap-2">
	<h1 class="text-2xl font-bold">Library</h1>
	<div class="flex gap-1">
		<a href="/history" class="flex items-center gap-1 rounded-full bg-neutral-800 px-3 py-1 text-sm"><Icon name="history" size={16} />History</a>
		<a href="/wrapped" class="flex items-center gap-1 rounded-full bg-neutral-800 px-3 py-1 text-sm"><Icon name="chart" size={16} />Wrapped</a>
		{#if isTauri}<a href="/downloads" class="flex items-center gap-1 rounded-full bg-neutral-800 px-3 py-1 text-sm"><Icon name="download" size={16} /><span class="sr-only sm:not-sr-only">Downloads</span></a>{/if}
	</div>
</div>
<div class="mb-4 flex gap-2" role="tablist">
	{#each tabs as t (t)}
		<button role="tab" aria-selected={tab === t} onclick={() => (tab = t)} class="rounded-full px-3 py-1 text-sm {tab === t ? 'bg-white text-black' : 'bg-neutral-800'}">{t}</button>
	{/each}
</div>

{#if tab === 'Liked'}
	{#await api.liked() then tracks}<TrackList {tracks} />{/await}
{:else}
	{#if tab === 'Playlists'}
		<div class="mb-2 flex gap-4 text-sm">
			<button onclick={newPlaylist} class="text-lime-400">+ New playlist</button>
			<button onclick={() => (newSmart = !newSmart)} aria-expanded={newSmart} class="text-lime-400">+ New smart playlist</button>
		</div>
		{#if newSmart}
			<div class="mb-4 space-y-2">
				<label class="sr-only" for="smart-name">Name</label>
				<input id="smart-name" bind:value={smartName} placeholder="Smart playlist name" class="w-full rounded bg-neutral-900 px-3 py-2" />
				<SmartRulesEditor saveLabel="Create" onsave={createSmart} oncancel={() => (newSmart = false)} />
			</div>
		{/if}
	{/if}
	{#key reload}
		{#await items(tab) then list}
			<ul>
				{#each list as it (it.id)}
					<li>
						<a href="/{it.kind}/{it.id}" class="flex items-center gap-3 py-2">
							{#if it.kind === 'playlist'}
								<PlaylistCover playlist={it} class="h-12 w-12 shrink-0" />
							{:else}
								<Cover id={it.cover_id} size={96} class="h-12 w-12 shrink-0 {it.kind === 'artist' ? 'rounded-full' : ''}" />
							{/if}
							<div class="min-w-0">
								<div class="truncate">{it.kind === 'album' ? it.title : 'name' in it ? it.name : ''}</div>
								<div class="truncate text-xs text-neutral-400">
									{it.kind === 'album' ? `${it.artist}${it.year ? ' · ' + it.year : ''}` : it.kind === 'playlist' ? `${it.track_count} songs` : it.kind === 'artist' ? `${it.album_count} albums` : ''}
								</div>
							</div>
						</a>
					</li>
				{/each}
			</ul>
		{:catch e}
			<p class="text-red-400" role="alert">{e}</p>
		{/await}
	{/key}
{/if}
