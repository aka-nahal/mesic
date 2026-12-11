<script lang="ts">
	// Search: a pill field (sticky on phones), recent searches and the genre grid while idle; then
	// the top result beside the first songs, shelves of artists, albums and playlists, and the rest
	// of the songs. `?genre=` shows one genre's albums; `?q=` keeps the query across Back.
	import { goto, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { albumsInGenre, collectGenres, genreGradient, genreHue } from '$lib/genres';
	import { paletteVars } from '$lib/palette';
	import { usePalette } from '$lib/palette.svelte';
	import { playback } from '$lib/playback.svelte';
	import { toastError } from '$lib/toast.svelte';
	import type { Album, Item, SearchResults } from '$lib/types';
	import { ui } from '$lib/ui.svelte';
	import EmptyState from '$lib/components/EmptyState.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import PageHeader from '$lib/components/PageHeader.svelte';
	import Shelf from '$lib/components/Shelf.svelte';
	import Skeleton from '$lib/components/Skeleton.svelte';
	import Tiles from '$lib/components/Tiles.svelte';
	import TrackList from '$lib/components/TrackList.svelte';
	import Cover from '$lib/components/Cover.svelte';
	import GenreGrid from '$lib/components/search/GenreGrid.svelte';
	import TopResult from '$lib/components/search/TopResult.svelte';
	import { itemHref } from '$lib/components/home/QuickPicks.svelte';

	type Filter = 'all' | 'songs' | 'artists' | 'albums' | 'playlists';

	let q = $state(page.url.searchParams.get('q') ?? '');
	let res = $state<SearchResults | null>(null);
	let searching = $state(false);
	let failed = $state(false);
	let filter = $state<Filter>('all');
	let recent = $state<string[]>([]);
	let input = $state<HTMLInputElement>();
	let timer: ReturnType<typeof setTimeout>;
	let seq = 0;

	// Writable: shallow replaceState (below) does not update page.url, so keepQuery clears it by hand.
	let genre = $derived(page.url.searchParams.get('genre'));
	let albumsP: Promise<Album[]> | null = null;
	const allAlbums = () => (albumsP ??= api.albums('newest').catch((e) => ((albumsP = null), Promise.reject(e))));
	let albums = $state<Album[] | null>(null);
	$effect(() => {
		allAlbums().then((a) => (albums = a)).catch(() => (albums = []));
	});
	const genres = $derived(albums ? collectGenres(albums) : null);

	api.recentSearches().then((r) => (recent = r.slice(0, 12))).catch(() => {});

	function keepQuery(term: string) {
		// location, not page.url: shallow replaceState does not update page.url.
		const url = new URL(location.href);
		if (term) url.searchParams.set('q', term);
		else url.searchParams.delete('q');
		url.searchParams.delete('genre');
		if (term) genre = null;
		if (url.href !== location.href) replaceState(url, page.state);
	}

	function run(immediate = false) {
		clearTimeout(timer);
		const term = q.trim();
		if (!term) {
			seq++;
			res = null;
			searching = false;
			keepQuery('');
			return;
		}
		searching = true;
		timer = setTimeout(
			async () => {
				const n = ++seq;
				let r: SearchResults | null = null;
				let bad = false;
				try {
					r = await api.search(term);
				} catch {
					bad = true;
				}
				if (n !== seq) return; // drop stale responses
				res = r;
				failed = bad;
				searching = false;
				filter = 'all';
				keepQuery(term);
			},
			immediate ? 0 : 200
		);
	}
	// A query in the URL (Back to this page) runs at once.
	if (page.url.searchParams.get('q')?.trim()) run(true);

	function clear() {
		q = '';
		run();
		input?.focus();
	}
	function onkeydown(e: KeyboardEvent) {
		if (e.key === 'Escape' && q) {
			e.preventDefault();
			e.stopPropagation();
			clear();
		} else if (e.key === 'Enter' && res?.top) {
			e.preventDefault();
			const t = res.top;
			if (t.kind === 'track') void playback.playTracks([t, ...res.tracks.filter((x) => x.id !== t.id)], 0, false, { kind: 'search', title: q.trim() });
			else void goto(itemHref(t));
		}
	}

	const total = $derived(res ? res.tracks.length + res.artists.length + res.albums.length + res.playlists.length : 0);
	const from = $derived({ kind: 'search' as const, title: `“${q.trim()}”` });
	const filters = $derived<{ v: Filter; label: string; n: number }[]>(
		res
			? [
					{ v: 'all' as Filter, label: 'All', n: total },
					{ v: 'songs' as Filter, label: 'Songs', n: res.tracks.length },
					{ v: 'artists' as Filter, label: 'Artists', n: res.artists.length },
					{ v: 'albums' as Filter, label: 'Albums', n: res.albums.length },
					{ v: 'playlists' as Filter, label: 'Playlists', n: res.playlists.length }
				].filter((f) => f.n > 0)
			: []
	);
	const tag = <K extends Item['kind'], T>(kind: K, xs: T[]) => xs.map((x) => ({ ...x, kind })) as unknown as Item[];

	// ---------- one genre ----------
	const inGenre = $derived(genre && albums ? albumsInGenre(albums, genre) : []);
	const genreArtists = $derived([...new Map(inGenre.map((a) => [a.artist_id, a.artist])).entries()]);
	const genreSongs = $derived(inGenre.reduce((s, a) => s + a.track_count, 0));
	const genrePal = usePalette(() => inGenre[0]?.cover_id);
	async function playGenre(shuffle: boolean) {
		try {
			const lists = await Promise.all(inGenre.slice(0, 20).map((a) => api.album(a.id)));
			const tracks = lists.flatMap((l) => l.tracks);
			if (!tracks.length) return;
			await playback.playTracks(tracks, shuffle ? Math.floor(Math.random() * tracks.length) : 0, shuffle, { kind: 'search', title: genre ?? '', href: `/search?genre=${encodeURIComponent(genre ?? '')}` });
		} catch (e) {
			toastError(e);
		}
	}
</script>

<svelte:head><title>{genre ?? 'Search'} · Mesic</title></svelte:head>

<PageHeader title="Search" avatar class={ui.wide ? '' : 'pb-4'} />

<div class="z-20 -mx-4 px-4 pb-2 {ui.wide ? '' : 'sticky bg-bg pt-[max(8px,env(safe-area-inset-top))]'}" style={ui.wide ? undefined : 'top: 0'}>
	<div class="relative max-w-[720px]">
		<Icon name="search" size={24} class="pointer-events-none absolute top-1/2 left-5 -translate-y-1/2 text-fg-2" />
		<input
			bind:this={input}
			id="search-input"
			bind:value={q}
			oninput={() => run()}
			{onkeydown}
			type="search"
			autocomplete="off"
			spellcheck="false"
			placeholder="Songs, artists, albums, playlists"
			aria-label="Search"
			class="search h-[52px] w-full rounded-full bg-high pr-14 pl-14 text-[16px] font-medium text-fg placeholder:text-fg-3"
		/>
		{#if searching}
			<span class="absolute top-1/2 right-5 h-5 w-5 -translate-y-1/2 animate-spin rounded-full border-2 border-fg/20 border-t-accent" aria-hidden="true"></span>
		{:else if q}
			<button type="button" class="icon-btn icon-btn-sm absolute top-1/2 right-2.5 -translate-y-1/2" onclick={clear} aria-label="Clear search"><Icon name="close" size={20} /></button>
		{:else if ui.wide}
			<kbd class="kbd pointer-events-none absolute top-1/2 right-5 -translate-y-1/2 rounded-xs border border-line px-1.5 py-0.5 text-caption font-semibold text-fg-3">Ctrl K</kbd>
		{/if}
	</div>
</div>

<div class="mt-6 flex flex-col {ui.wide ? 'gap-10' : 'gap-8'}">
	{#if q.trim() && res}
		{#if total === 0 && !res.top}
			<EmptyState icon="search" title="No results for “{q.trim()}”" body="Check the spelling or try fewer words." />
		{:else}
			{#if filters.length > 2}
				<div class="-mt-2 flex flex-wrap gap-2" role="tablist" aria-label="Show">
					{#each filters as f (f.v)}
						<button type="button" role="tab" class="chip" aria-selected={filter === f.v} onclick={() => (filter = f.v)}>{f.label}</button>
					{/each}
				</div>
			{/if}
			{#if filter === 'all'}
				{#if res.top || res.tracks.length}
					<div class="grid gap-8 {ui.wide && res.top && res.tracks.length ? 'grid-cols-[minmax(0,5fr)_minmax(0,7fr)]' : 'grid-cols-[minmax(0,1fr)]'}">
						{#if res.top}
							<section aria-labelledby="top-title">
								<h2 id="top-title" class="mb-4 text-title-lg">Top result</h2>
								<TopResult item={res.top} />
							</section>
						{/if}
						{#if res.tracks.length}
							<section aria-labelledby="songs-title">
								<div class="mb-4 flex items-end justify-between gap-3">
									<h2 id="songs-title" class="text-title-lg">Songs</h2>
									{#if res.tracks.length > 4}<button type="button" class="text-label text-fg-2 hover:text-fg hover:underline" onclick={() => (filter = 'songs')}>See all</button>{/if}
								</div>
								<TrackList tracks={res.tracks.slice(0, 4)} {from} />
							</section>
						{/if}
					</div>
				{/if}
				{#if res.artists.length}<Shelf title="Artists"><Tiles items={tag('artist', res.artists)} layout="inline" /></Shelf>{/if}
				{#if res.albums.length}<Shelf title="Albums"><Tiles items={tag('album', res.albums)} layout="inline" /></Shelf>{/if}
				{#if res.playlists.length}<Shelf title="Playlists"><Tiles items={tag('playlist', res.playlists)} layout="inline" /></Shelf>{/if}
				{#if res.tracks.length > 4}
					<section aria-labelledby="more-title">
						<h2 id="more-title" class="mb-4 text-title-lg">More songs</h2>
						<TrackList tracks={res.tracks.slice(4)} {from} />
					</section>
				{/if}
			{:else if filter === 'songs'}
				<TrackList tracks={res.tracks} {from} />
			{:else if filter === 'artists'}
				<Tiles items={tag('artist', res.artists)} layout="grid" />
			{:else if filter === 'albums'}
				<Tiles items={tag('album', res.albums)} layout="grid" />
			{:else}
				<Tiles items={tag('playlist', res.playlists)} layout="grid" />
			{/if}
		{/if}
	{:else if q.trim() && failed}
		<EmptyState icon="error" title="Search didn't work" body="Check your connection to the server and try again.">
			{#snippet action()}<button type="button" class="btn btn-secondary" onclick={() => run(true)}><Icon name="refresh" size={20} />Try again</button>{/snippet}
		</EmptyState>
	{:else if q.trim()}
		<Skeleton kind="rows" count={6} />
	{:else if genre}
		<!-- One genre -->
		<section class="relative overflow-hidden rounded-lg text-white {ui.wide ? 'p-8' : 'p-5'}" style="{paletteVars(genrePal.palette, 'dark')}; background: {inGenre.length ? 'linear-gradient(135deg, var(--pal-backdrop), var(--pal-deep))' : genreGradient(genreHue(genre))}">
			<div class="pointer-events-none absolute -right-20 -bottom-28 h-72 w-1/2 rounded-full opacity-45 blur-3xl" style="background: var(--pal-glow)" aria-hidden="true"></div>
			<div class="relative flex items-center gap-6">
				<div class="min-w-0 flex-1">
					<div class="flex items-center gap-3">
						<a href="/search" class="icon-btn h-9 w-9 bg-black/25 text-white hover:!bg-black/40 hover:!text-white" aria-label="Back to search"><Icon name="back" size={20} /></a>
						<p class="eyebrow text-white/80">Genre</p>
					</div>
					<h1 class="hero-title mt-4 line-clamp-2 break-words">{genre}</h1>
					{#if albums}
						<p class="mt-2 text-body-sm text-white/80">{inGenre.length} {inGenre.length === 1 ? 'album' : 'albums'} · {genreArtists.length} {genreArtists.length === 1 ? 'artist' : 'artists'} · {genreSongs} {genreSongs === 1 ? 'song' : 'songs'}</p>
					{/if}
					{#if inGenre.length}
						<div class="mt-5 flex items-center gap-2">
							<button type="button" class="play-btn play-btn-accent h-14 w-14" onclick={() => playGenre(false)} aria-label="Play {genre}"><Icon name="play" size={30} /></button>
							<button type="button" class="icon-btn text-white/85 hover:!text-white" onclick={() => playGenre(true)} aria-label="Shuffle {genre}"><Icon name="shuffle" /></button>
						</div>
					{/if}
				</div>
				{#if ui.wide && inGenre.length}
					<div class="relative mr-2 h-[180px] w-[300px] shrink-0" aria-hidden="true">
						{#each inGenre.slice(0, 3).reverse() as a, i (a.id)}
							{@const n = Math.min(3, inGenre.length)}
							<span class="absolute top-1/2 overflow-hidden rounded-art shadow-art" style="right: {(n - 1 - i) * 52}px; width: {180 - (n - 1 - i) * 24}px; height: {180 - (n - 1 - i) * 24}px; transform: translateY(-50%); opacity: {1 - (n - 1 - i) * 0.12}">
								<Cover id={a.cover_id} size={400} radius="none" class="h-full w-full" />
							</span>
						{/each}
					</div>
				{/if}
			</div>
		</section>
		{#if albums && !inGenre.length}
			<EmptyState icon="album" title="Nothing in {genre}" body="No albums in your library are tagged with this genre." />
		{:else if !albums}
			<Skeleton kind="grid" count={6} />
		{:else}
			{#if genreArtists.length > 1}
				<div class="-mt-4 flex flex-wrap gap-2">
					{#each genreArtists.slice(0, 12) as [id, name] (id)}
						<a href="/artist/{id}" class="chip"><Icon name="person" size={16} />{name}</a>
					{/each}
				</div>
			{/if}
			<section aria-labelledby="genre-albums">
				<h2 id="genre-albums" class="mb-4 text-title-lg">Albums</h2>
				<Tiles items={tag('album', inGenre)} layout="grid" />
			</section>
		{/if}
	{:else}
		<!-- Idle -->
		{#if recent.length}
			<section aria-labelledby="recent-title">
				<h2 id="recent-title" class="mb-3 text-title-lg">Recent searches</h2>
				<div class="flex flex-wrap gap-2">
					{#each recent as r (r)}
						<button type="button" class="chip" onclick={() => ((q = r), run(true))}><Icon name="history" size={16} />{r}</button>
					{/each}
				</div>
			</section>
		{/if}
		<section aria-labelledby="browse-title">
			<p class="eyebrow mb-1">From your library</p>
			<h2 id="browse-title" class="mb-4 text-title-lg">Browse by genre</h2>
			{#if genres === null}
				<div class="grid grid-cols-2 gap-3 desk:grid-cols-4 wide:grid-cols-6">
					{#each { length: 12 } as _, i (i)}<div class="skeleton h-24 rounded-md"></div>{/each}
				</div>
			{:else if genres.length}
				<GenreGrid {genres} />
			{:else}
				<p class="text-body text-fg-2">Genres show up here once your albums have genre tags.</p>
			{/if}
		</section>
		{#if ui.wide}
			<p class="flex flex-wrap items-center gap-x-4 gap-y-2 text-caption text-fg-3">
				<span><kbd class="kbd">/</kbd> or <kbd class="kbd">Ctrl K</kbd> search from anywhere</span>
				<span><kbd class="kbd">Enter</kbd> play or open the top result</span>
				<span><kbd class="kbd">Esc</kbd> clear</span>
			</p>
		{/if}
	{/if}
</div>

<style>
	.search {
		outline: none;
		transition: box-shadow var(--dur-fast);
	}
	.search:focus {
		box-shadow:
			0 0 0 1.6px var(--m-accent),
			0 0 0 6px color-mix(in srgb, var(--m-accent) 18%, transparent);
	}
	.search::-webkit-search-cancel-button {
		display: none;
	}
	.kbd {
		display: inline-block;
		padding: 1px 6px;
		border-radius: var(--radius-xs);
		border: 1px solid var(--m-line);
		font: inherit;
		font-weight: 600;
		color: var(--m-fg-2);
	}
</style>
