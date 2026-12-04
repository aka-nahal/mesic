<script lang="ts">
	import { api } from '$lib/api';
	import type { Item } from '$lib/types';
	import TrackList from '$lib/components/TrackList.svelte';
	import Cover from '$lib/components/Cover.svelte';
	import Icon from '$lib/components/Icon.svelte';

	const tabs = ['Playlists', 'Artists', 'Albums', 'Liked'] as const;
	let tab = $state<(typeof tabs)[number]>('Playlists');
	let reload = $state(0);

	async function items(t: typeof tab): Promise<Item[]> {
		if (t === 'Artists') return (await api.artists()).map((x) => ({ ...x, kind: 'artist' as const }));
		if (t === 'Albums') return (await api.albums('newest')).map((x) => ({ ...x, kind: 'album' as const }));
		return (await api.playlists()).map((x) => ({ ...x, kind: 'playlist' as const }));
	}
	async function newPlaylist() {
		const name = prompt('Playlist name');
		if (name) await api.createPlaylist(name).then(() => reload++);
	}
</script>

<div class="my-4 flex items-center justify-between">
	<h1 class="text-2xl font-bold">Library</h1>
	<a href="/downloads" class="flex items-center gap-1 rounded-full bg-neutral-800 px-3 py-1 text-sm"><Icon name="download" size={16} />Downloads</a>
</div>
<div class="mb-4 flex gap-2" role="tablist">
	{#each tabs as t (t)}
		<button role="tab" aria-selected={tab === t} onclick={() => (tab = t)} class="rounded-full px-3 py-1 text-sm {tab === t ? 'bg-white text-black' : 'bg-neutral-800'}">{t}</button>
	{/each}
</div>

{#if tab === 'Liked'}
	{#await api.liked() then tracks}<TrackList {tracks} />{/await}
{:else}
	{#if tab === 'Playlists'}<button onclick={newPlaylist} class="mb-2 text-sm text-lime-400">+ New playlist</button>{/if}
	{#key reload}
		{#await items(tab) then list}
			<ul>
				{#each list as it (it.id)}
					<li>
						<a href="/{it.kind}/{it.id}" class="flex items-center gap-3 py-2">
							<Cover id={it.cover_id} size={96} class="h-12 w-12 shrink-0 {it.kind === 'artist' ? 'rounded-full' : ''}" />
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
