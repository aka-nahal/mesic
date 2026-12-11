<script lang="ts">
	// Library: playlists, albums, artists and Liked Songs (`?tab=`), with a find field, Recent / A–Z
	// sorting and a grid or list view (remembered). Playlists are created in sheets. Phones also get
	// shortcuts to Friends, History and Wrapped here.
	import { replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { badgeCount, friendreqs } from '$lib/friendreqs.svelte';
	import { library } from '$lib/library.svelte';
	import { playback } from '$lib/playback.svelte';
	import { songCount, totalDuration } from '$lib/playlists';
	import { load, save } from '$lib/store';
	import type { Album, Artist, Item, Track } from '$lib/types';
	import { addToPlaylist, ui } from '$lib/ui.svelte';
	import EmptyState from '$lib/components/EmptyState.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Menu from '$lib/components/Menu.svelte';
	import PageHeader from '$lib/components/PageHeader.svelte';
	import Skeleton from '$lib/components/Skeleton.svelte';
	import Tiles from '$lib/components/Tiles.svelte';
	import TrackList from '$lib/components/TrackList.svelte';
	import LibraryList from '$lib/components/library/LibraryList.svelte';
	import NewPlaylistSheet from '$lib/components/library/NewPlaylistSheet.svelte';
	import NewSmartPlaylistSheet from '$lib/components/library/NewSmartPlaylistSheet.svelte';

	type Tab = 'playlists' | 'albums' | 'artists' | 'liked';
	const TABS: { v: Tab; label: string }[] = [
		{ v: 'playlists', label: 'Playlists' },
		{ v: 'albums', label: 'Albums' },
		{ v: 'artists', label: 'Artists' },
		{ v: 'liked', label: 'Liked Songs' }
	];
	// Writable: shallow replaceState does not update page.url, so setTab also sets it directly.
	let tab = $derived.by((): Tab => {
		const t = page.url.searchParams.get('tab');
		return TABS.some((x) => x.v === t) ? (t as Tab) : 'playlists';
	});
	function setTab(t: Tab) {
		const url = new URL(location.href);
		if (t === 'playlists') url.searchParams.delete('tab');
		else url.searchParams.set('tab', t);
		find = '';
		tab = t;
		replaceState(url, page.state);
	}

	let view = $state<'grid' | 'list'>(load<string>('mesic.library.view', 'grid') === 'list' ? 'list' : 'grid');
	$effect(() => save('mesic.library.view', view));
	let sort = $state<'recent' | 'az'>('recent');
	let find = $state('');
	let newOpen = $state(false);
	let smartOpen = $state(false);

	// Albums, artists and liked songs load when their tab first opens.
	let albums = $state<Album[] | null>(null);
	let artists = $state<Artist[] | null>(null);
	let liked = $state<Track[] | null>(null);
	let failed = $state<Tab | null>(null);
	let attempt = $state(0);
	$effect(() => {
		void attempt;
		const t = tab;
		const fail = () => (failed = t);
		if (t === 'albums' && !albums) api.albums('newest').then((a) => (albums = a), fail);
		else if (t === 'artists' && !artists) api.artists().then((a) => (artists = a), fail);
		else if (t === 'liked') api.liked().then((x) => (liked = x), fail);
		else if (t === 'playlists') void library.load();
	});
	function retry() {
		failed = null;
		if (tab === 'playlists') void library.refreshPlaylists();
		attempt++;
	}

	const nameOf = (it: Item) => (it.kind === 'album' || it.kind === 'track' || it.kind === 'mix' ? it.title : it.name);
	const items = $derived.by((): Item[] | null => {
		const raw: Item[] | null =
			tab === 'playlists'
				? library.loaded
					? library.playlists.map((p) => ({ ...p, kind: 'playlist' as const }))
					: null
				: tab === 'albums'
					? (albums?.map((a) => ({ ...a, kind: 'album' as const })) ?? null)
					: tab === 'artists'
						? (artists?.map((a) => ({ ...a, kind: 'artist' as const })) ?? null)
						: null;
		if (!raw) return null;
		const q = find.trim().toLowerCase();
		const hits = q ? raw.filter((it) => nameOf(it).toLowerCase().includes(q) || (it.kind === 'album' && it.artist.toLowerCase().includes(q))) : raw;
		return sort === 'az' ? [...hits].sort((a, b) => nameOf(a).localeCompare(nameOf(b), undefined, { sensitivity: 'base' })) : hits;
	});
	const noun = $derived(tab === 'playlists' ? 'playlists' : tab === 'albums' ? 'albums' : 'artists');

	// Liked Songs
	const likedFrom = { kind: 'liked' as const, title: 'Liked Songs', href: '/library?tab=liked' };
	const likedPlaying = $derived(!!playback.current && playback.from?.kind === 'liked');
	function playLiked(shuffle = false) {
		if (!liked?.length) return;
		if (!shuffle && likedPlaying) return void playback.toggle();
		void playback.playTracks(liked, shuffle ? Math.floor(Math.random() * liked.length) : 0, shuffle, likedFrom);
	}
	const requests = $derived(friendreqs.incoming.length);
</script>

{#snippet likedMenu()}
	<Menu
		label="More options for Liked Songs"
		title="Liked Songs"
		items={[
			{ label: 'Add to playlist…', icon: 'playlist-add', onclick: () => liked && addToPlaylist(liked) },
			{ label: 'Play next', icon: 'queue-next', onclick: () => liked && void playback.playNext(liked) },
			{ label: 'Add to queue', icon: 'queue-music', onclick: () => liked && void playback.enqueue(liked) }
		]}
	/>
{/snippet}

<svelte:head><title>{tab === 'liked' ? 'Liked Songs' : 'Library'} · Mesic</title></svelte:head>

<PageHeader title="Library" overline="Your collection" avatar>
	{#snippet actions()}
		{#if ui.wide}
			<button type="button" class="btn btn-ghost" onclick={() => (smartOpen = true)}><Icon name="sparkle" size={20} />Smart playlist</button>
			<button type="button" class="btn btn-secondary" onclick={() => (newOpen = true)}><Icon name="add" size={20} />New playlist</button>
		{/if}
	{/snippet}
</PageHeader>

{#if !ui.wide}
	<nav class="-mt-2 mb-5 flex gap-2 overflow-x-auto pb-1" aria-label="More in your library">
		<a href="/friends" class="chip shrink-0">
			<Icon name="friends" size={18} />Friends
			{#if requests}<span class="ml-0.5 grid h-[18px] min-w-[18px] place-items-center rounded-full bg-accent px-1 text-[11px] font-extrabold text-on-accent" aria-label="{requests} waiting">{badgeCount(requests)}</span>{/if}
		</a>
		<a href="/history" class="chip shrink-0"><Icon name="history" size={18} />History</a>
		<a href="/wrapped" class="chip shrink-0"><Icon name="wrapped" size={18} />Wrapped</a>
	</nav>
{/if}

<div class="flex gap-2 overflow-x-auto pb-1" role="tablist" aria-label="Library">
	{#each TABS as t (t.v)}
		<button type="button" role="tab" class="chip h-9 shrink-0 px-4 text-[14px]" aria-selected={tab === t.v} onclick={() => setTab(t.v)}>{t.label}</button>
	{/each}
</div>

{#if tab === 'liked'}
	<div class="mt-2">
		{#if failed === 'liked'}
			<EmptyState icon="error" title="Liked Songs didn't load" body="Check your connection to the server and try again.">
				{#snippet action()}<button type="button" class="btn btn-secondary" onclick={retry}><Icon name="refresh" size={20} />Try again</button>{/snippet}
			</EmptyState>
		{:else if liked === null}
			<Skeleton kind="rows" count={8} class="mt-6" />
		{:else}
			<section class="liked relative mt-4 flex items-center gap-5 overflow-hidden rounded-lg border border-line p-4 {ui.wide ? 'p-6' : ''}" aria-label="Liked Songs">
				<span class="grid shrink-0 place-items-center rounded-art shadow-art {ui.wide ? 'h-[132px] w-[132px]' : 'h-24 w-24'}" style="background: var(--grad-signature)"><Icon name="heart-fill" class="h-[42%] w-[42%] text-white" /></span>
				<div class="min-w-0 flex-1">
					<p class="eyebrow">Playlist</p>
					<h2 class="mt-1 truncate {ui.wide ? 'text-headline-lg' : 'text-headline'}">Liked Songs</h2>
					<p class="mt-1.5 text-body-sm text-fg-2">{songCount(liked.length)}{#if liked.length}<span class="mx-1.5" aria-hidden="true">·</span>{totalDuration(liked.reduce((s, t) => s + t.duration_ms, 0))}{/if}</p>
					{#if !ui.wide && liked.length}
						<div class="mt-3 flex items-center gap-1">
							<button type="button" class="play-btn play-btn-accent h-11 w-11" onclick={() => playLiked()} aria-label={likedPlaying && playback.playing ? 'Pause' : 'Play Liked Songs'}><Icon name={likedPlaying && playback.playing ? 'pause' : 'play'} size={24} /></button>
							<button type="button" class="icon-btn" onclick={() => playLiked(true)} aria-label="Shuffle Liked Songs"><Icon name="shuffle" /></button>
							{@render likedMenu()}
						</div>
					{/if}
				</div>
				{#if ui.wide && liked.length}
					<div class="flex shrink-0 items-center gap-2 self-end">
						{@render likedMenu()}
						<button type="button" class="icon-btn" onclick={() => playLiked(true)} aria-label="Shuffle Liked Songs"><Icon name="shuffle" /></button>
						<button type="button" class="play-btn play-btn-accent h-14 w-14" onclick={() => playLiked()} aria-label={likedPlaying && playback.playing ? 'Pause' : 'Play Liked Songs'}><Icon name={likedPlaying && playback.playing ? 'pause' : 'play'} size={30} /></button>
					</div>
				{/if}
			</section>
			<div class="mt-6">
				{#if liked.length}
					<TrackList tracks={liked} from={likedFrom} />
				{:else}
					<EmptyState icon="heart" title="Songs you like show up here" body="Tap the heart on any song to save it." />
				{/if}
			</div>
		{/if}
	</div>
{:else}
	<div class="mt-4 flex flex-wrap items-center gap-2">
		<label class="relative min-w-0 flex-1 basis-56 desk:max-w-[320px]">
			<span class="sr-only">Find in {noun}</span>
			<Icon name="search" size={20} class="pointer-events-none absolute top-1/2 left-3.5 -translate-y-1/2 text-fg-3" />
			<input bind:value={find} type="search" placeholder="Find in {noun}" class="field h-10 rounded-full py-0 pr-4 pl-11 text-[14px] pointer-coarse:text-[16px]" />
		</label>
		<div class="ml-auto flex items-center gap-1">
			<Menu
				label="Sort: {sort === 'az' ? 'A to Z' : 'Recent'}"
				icon="sort"
				title="Sort by"
				items={[
					{ label: sort === 'recent' ? 'Recent ✓' : 'Recent', icon: 'history', onclick: () => (sort = 'recent') },
					{ label: sort === 'az' ? 'A to Z ✓' : 'A to Z', icon: 'sort', onclick: () => (sort = 'az') }
				]}
			/>
			<span class="hidden text-label text-fg-2 desk:inline">{sort === 'az' ? 'A–Z' : 'Recent'}</span>
			<button type="button" class="icon-btn after:hidden" onclick={() => (view = view === 'grid' ? 'list' : 'grid')} aria-label={view === 'grid' ? 'Show as list' : 'Show as grid'}>
				<Icon name={view === 'grid' ? 'list' : 'grid'} />
			</button>
		</div>
	</div>
	{#if tab === 'playlists' && !ui.wide}
		<div class="mt-3 flex flex-wrap gap-2">
			<button type="button" class="btn btn-secondary h-10 flex-1 basis-36 px-4" onclick={() => (newOpen = true)}><Icon name="add" size={20} />New playlist</button>
			<button type="button" class="btn btn-ghost h-10 flex-1 basis-36 px-4" onclick={() => (smartOpen = true)}><Icon name="sparkle" size={20} />Smart playlist</button>
		</div>
	{/if}

	<div class="mt-5">
		{#if failed === tab || (tab === 'playlists' && library.failed && !library.loaded)}
			<EmptyState icon="error" title="Your {noun} didn't load" body="Check your connection to the server and try again.">
				{#snippet action()}<button type="button" class="btn btn-secondary" onclick={retry}><Icon name="refresh" size={20} />Try again</button>{/snippet}
			</EmptyState>
		{:else if items === null}
			<Skeleton kind={view === 'grid' ? 'grid' : 'rows'} count={view === 'grid' ? 12 : 8} />
		{:else if !items.length && find.trim()}
			<EmptyState icon="search" title="No {noun} match “{find.trim()}”" body="Try another name." />
		{:else if !items.length}
			{#if tab === 'playlists'}
				<EmptyState icon="queue-music" title="Make your first playlist" body="Collect songs for any mood, or let a smart playlist fill itself from rules.">
					{#snippet action()}<button type="button" class="btn btn-primary" onclick={() => (newOpen = true)}><Icon name="add" size={20} />New playlist</button>{/snippet}
				</EmptyState>
			{:else}
				<EmptyState icon={tab === 'albums' ? 'album' : 'person'} title="No {noun} yet" body="Add music to your server and it shows up here." />
			{/if}
		{:else}
			{#if tab === 'playlists' && !find.trim()}
				{@const likedCount = liked?.length}
				{#if view === 'list'}
					<LibraryList {items}>
						{#snippet lead()}
							<li>
								<a href="/library?tab=liked" class="flex h-[76px] items-center gap-3 rounded-sm px-2 transition-colors hover:bg-fg/6" onclick={(e) => (e.preventDefault(), setTab('liked'))}>
									<span class="grid h-16 w-16 shrink-0 place-items-center rounded-art-sm" style="background: var(--grad-signature)"><Icon name="heart-fill" size={28} class="text-white" /></span>
									<span class="min-w-0 flex-1">
										<span class="block truncate text-body-strong">Liked Songs</span>
										<span class="mt-0.5 block truncate text-body-sm text-fg-2">Playlist{likedCount != null ? ` · ${songCount(likedCount)}` : ''}</span>
									</span>
									<Icon name="chevron-right" class="mr-2 text-fg-3" />
								</a>
							</li>
						{/snippet}
					</LibraryList>
				{:else}
					<div class="tiles grid gap-2">
						<a href="/library?tab=liked" class="press group rounded-md p-2 transition-colors hover:bg-high" onclick={(e) => (e.preventDefault(), setTab('liked'))}>
							<span class="grid aspect-square w-full place-items-center rounded-art" style="background: var(--grad-signature)"><Icon name="heart-fill" class="h-[34%] w-[34%] text-white" /></span>
							<span class="mt-2.5 block truncate text-[14px] font-semibold">Liked Songs</span>
							<span class="mt-0.5 block truncate text-body-sm text-fg-2">Your favourites</span>
						</a>
						<Tiles {items} layout="inline" />
					</div>
				{/if}
			{:else if view === 'list'}
				<LibraryList {items} />
			{:else}
				<Tiles {items} layout="grid" />
			{/if}
		{/if}
	</div>
{/if}

<NewPlaylistSheet open={newOpen} onclose={() => (newOpen = false)} />
<NewSmartPlaylistSheet open={smartOpen} onclose={() => (smartOpen = false)} />

<style>
	.liked {
		background:
			radial-gradient(80% 140% at 0% 0%, rgb(212 42 108 / 0.22), transparent 70%),
			radial-gradient(60% 120% at 100% 100%, rgb(107 43 217 / 0.16), transparent 70%),
			var(--m-surface);
	}
	:global([data-desktop]) .liked {
		background:
			radial-gradient(80% 140% at 0% 0%, rgb(212 42 108 / 0.22), transparent 70%),
			radial-gradient(60% 120% at 100% 100%, rgb(107 43 217 / 0.16), transparent 70%),
			var(--m-raised);
	}
	.tiles {
		grid-template-columns: repeat(auto-fill, minmax(var(--tile-w), 1fr));
	}
	.tiles > :global(.tile) {
		width: auto;
	}
</style>
