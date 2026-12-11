<script lang="ts">
	import { page } from '$app/state';
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { smartShuffle } from '$lib/discovery';
	import { share, updatePlaylist } from '$lib/social';
	import { forgetImage } from '$lib/rest';
	import { load, save } from '$lib/store';
	import { library } from '$lib/library.svelte';
	import { session } from '$lib/session.svelte';
	import { playlistKind, songCount, totalDuration } from '$lib/playlists';
	import { errorText, toast, toastError } from '$lib/toast.svelte';
	import type { PlayFrom, Playlist, ShuffleItem, Track } from '$lib/types';
	import { addToPlaylist, ui } from '$lib/ui.svelte';
	import Avatar from '$lib/components/Avatar.svelte';
	import Collaborators from '$lib/components/Collaborators.svelte';
	import EmptyState from '$lib/components/EmptyState.svelte';
	import Hero from '$lib/components/Hero.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Menu, { type MenuItem } from '$lib/components/Menu.svelte';
	import PlaylistCover from '$lib/components/PlaylistCover.svelte';
	import PlaylistDetailsSheet from '$lib/components/playlist/PlaylistDetailsSheet.svelte';
	import Sheet from '$lib/components/Sheet.svelte';
	import Skeleton from '$lib/components/Skeleton.svelte';
	import SmartRulesEditor from '$lib/components/SmartRulesEditor.svelte';
	import TrackList from '$lib/components/TrackList.svelte';

	const id = $derived(Number(page.params.id));
	let data = $state<{ playlist: Playlist; tracks: Track[] } | null>(null);
	let failed = $state('');
	let bust = $state(0);
	let panel = $state<'none' | 'rules' | 'people' | 'details'>('none');
	let descOpen = $state(false);
	let descEl = $state<HTMLElement>();
	let descClamped = $state(false);
	/** Smart shuffle on/off per playlist (this device). */
	let smartOn = $state(false);
	let shuffled = $state<ShuffleItem[] | null>(null);
	let shuffling = $state(false);
	let seq = 0;

	async function fetchPlaylist(keep = false) {
		const n = ++seq;
		const want = id;
		if (!keep) {
			data = null;
			failed = '';
		}
		try {
			const r = await api.playlist(want);
			if (n === seq) {
				data = r;
				failed = '';
			}
		} catch (e) {
			if (n === seq && !keep) failed = errorText(e);
			else if (n === seq) toastError(e);
		}
	}
	$effect(() => {
		void id;
		descOpen = false;
		panel = 'none';
		void fetchPlaylist();
	});
	$effect(() => {
		smartOn = !!load<Record<string, boolean>>('mesic.smartShuffle', {})[id];
		shuffled = null;
	});
	// "More" only when the description is actually cut off.
	$effect(() => {
		void data?.playlist.description;
		void ui.wide;
		if (!descEl || descOpen) return;
		const el = descEl;
		const check = () => (descClamped = el.scrollHeight > el.clientHeight + 1);
		check();
		const ro = new ResizeObserver(check);
		ro.observe(el);
		return () => ro.disconnect();
	});

	const playlist = $derived(data?.playlist ?? null);
	const tracks = $derived(data?.tracks ?? []);
	const owner = $derived(!!playlist && session.user?.id === playlist.owner_id);
	const smart = $derived(!!playlist?.smart_rules);
	const list = $derived(smartOn && shuffled ? shuffled : tracks);
	const href = $derived(`/playlist/${id}`);
	const from = $derived<PlayFrom | null>(playlist ? { kind: 'playlist', title: playlist.name, href } : null);
	const isThis = $derived(playback.from?.kind === 'playlist' && playback.from.href === href && !!playback.current);
	const paletteId = $derived(playlist?.cover_id ?? tracks.find((t) => t.cover_id)?.cover_id ?? null);

	const remove = (position: number) =>
		api
			.playlistRemove(id, [position])
			.then(() => fetchPlaylist(true))
			.then(() => library.refreshPlaylists())
			.catch(toastError);

	function setSmart(on: boolean) {
		smartOn = on;
		save('mesic.smartShuffle', { ...load<Record<string, boolean>>('mesic.smartShuffle', {}), [id]: on });
		shuffled = null;
	}
	async function reshuffle() {
		shuffling = true;
		try {
			shuffled = await smartShuffle(id);
			if (!shuffled) {
				smartOn = false;
				toast('Smart shuffle isn’t available on this server');
			}
		} catch (e) {
			smartOn = false;
			toastError(e);
		} finally {
			shuffling = false;
		}
	}
	$effect(() => {
		if (smartOn && !shuffled && !shuffling && data) void reshuffle();
	});

	async function saveRules(p: Playlist, rules: Record<string, unknown>) {
		try {
			await updatePlaylist(p.id, { smart_rules: rules });
			panel = 'none';
			forgetImage(`playlists/${p.id}/cover`);
			bust++;
			shuffled = null;
			await fetchPlaylist(true);
			void library.refreshPlaylists();
			toast('Rules saved', 'success');
		} catch (e) {
			toastError(e);
		}
	}
	function play() {
		if (!list.length) return;
		if (isThis) return void playback.toggle();
		void playback.playTracks(list, 0, false, from);
	}
	function playShuffle() {
		if (!tracks.length) return;
		if (smartOn && shuffled) return void playback.playTracks(shuffled, 0, false, from);
		void playback.playTracks(tracks, Math.floor(Math.random() * tracks.length), true, from);
	}

	const menu = $derived.by<MenuItem[]>(() => {
		if (!playlist) return [];
		const items: MenuItem[] = [];
		if (owner) {
			items.push({ label: 'Edit details', icon: 'edit', onclick: () => (panel = 'details') });
			if (smart) items.push({ label: 'Edit rules', icon: 'tune', onclick: () => (panel = 'rules') });
			else items.push({ label: 'Collaborators', icon: 'person-add', onclick: () => (panel = 'people') });
		}
		items.push(
			{ label: 'Play next', icon: 'queue-next', disabled: !list.length, onclick: () => (playback.playNext(list), toast(`${playlist.name} plays next`)) },
			{ label: 'Add to queue', icon: 'queue-music', disabled: !list.length, onclick: () => (playback.enqueue(list), toast('Added to queue')) },
			{ label: 'Add to playlist…', icon: 'playlist-add', disabled: !list.length, onclick: () => addToPlaylist(list) },
			{ label: 'Share', icon: 'share', onclick: () => void share('playlist', playlist.id) }
		);
		return items;
	});
</script>

<svelte:head><title>{playlist ? `${playlist.name} · Mesic` : 'Playlist · Mesic'}</title></svelte:head>

{#if failed}
	<EmptyState icon="queue-music" title="This playlist didn't load" body="It may have been deleted, or the server can't be reached.">
		{#snippet action()}<button class="btn btn-secondary" onclick={() => fetchPlaylist()}><Icon name="refresh" size={18} />Try again</button>{/snippet}
	</EmptyState>
{:else if !playlist}
	<Skeleton kind="hero" class={ui.wide ? 'pt-10' : 'pt-6'} />
	<div class="mt-8 flex items-center gap-3"><div class="skeleton h-8 w-32 rounded-full"></div><div class="skeleton h-10 w-10 rounded-full"></div></div>
	<Skeleton kind="rows" count={8} class="mt-6" />
{:else}
	<Hero coverId={paletteId} kind={playlistKind(playlist)} title={playlist.name} playing={isThis && playback.playing} onplay={list.length ? play : undefined} onshuffle={tracks.length ? playShuffle : undefined}>
		{#snippet art()}
			{#if owner}
				<button type="button" class="group relative block h-full w-full" onclick={() => (panel = 'details')} aria-label="Edit details of {playlist.name}">
					<PlaylistCover {playlist} {bust} radius="none" class="h-full w-full" />
					<span class="absolute inset-0 flex flex-col items-center justify-center gap-2 bg-black/55 text-label text-white opacity-0 transition-opacity duration-150 group-hover:opacity-100 group-focus-visible:opacity-100" aria-hidden="true">
						<Icon name="edit" size={34} />Choose image
					</span>
				</button>
			{:else}
				<PlaylistCover {playlist} {bust} radius="none" class="h-full w-full" />
			{/if}
		{/snippet}
		{#snippet description()}
			{#if playlist.description}
				<div class="max-w-2xl {ui.wide ? '' : 'mx-auto'}">
					<p bind:this={descEl} class="text-body break-words whitespace-pre-line text-fg-2 {descOpen ? '' : 'line-clamp-2'}">{playlist.description}</p>
					{#if descClamped || descOpen}
						<button type="button" class="mt-1 text-label text-fg hover:underline" aria-expanded={descOpen} onclick={() => (descOpen = !descOpen)}>{descOpen ? 'Less' : 'More'}</button>
					{/if}
				</div>
			{:else if owner && ui.wide}
				<button type="button" class="text-body-sm text-fg-3 hover:text-fg-2" onclick={() => (panel = 'details')}>Add a description</button>
			{/if}
		{/snippet}
		{#snippet meta()}
			<span class="inline-flex items-center gap-1.5 font-semibold text-fg"><Avatar name={playlist.owner} size={22} />{playlist.owner}</span>
			<span aria-hidden="true">·</span>
			<span>{songCount(playlist.track_count)}</span>
			{#if playlist.duration_ms > 0}<span aria-hidden="true">·</span><span>{totalDuration(playlist.duration_ms)}</span>{/if}
		{/snippet}
		{#snippet actions()}
			<button type="button" onclick={() => setSmart(!smartOn)} aria-pressed={smartOn} class="chip gap-1.5" title="Mix in songs you might like">
				<Icon name="sparkle" size={16} />Smart shuffle
			</button>
			<button type="button" class="icon-btn" aria-label="Share {playlist.name}" onclick={() => share('playlist', playlist.id)}><Icon name="share" /></button>
			{#if owner && !smart && ui.wide}
				<button type="button" class="icon-btn" aria-label="Collaborators" onclick={() => (panel = 'people')}><Icon name="person-add" /></button>
			{/if}
			{#if owner && smart && ui.wide}
				<button type="button" class="icon-btn" aria-label="Edit rules" onclick={() => (panel = 'rules')}><Icon name="tune" /></button>
			{/if}
			<Menu items={menu} label="More options for {playlist.name}" title={playlist.name} />
		{/snippet}
	</Hero>

	<div class="mt-4">
		{#if smartOn}
			<div class="mb-3 flex items-center gap-3 rounded-md bg-accent-soft px-4 py-2.5 text-body-sm" role="status">
				<Icon name="sparkle" size={18} class="shrink-0 text-accent-strong" />
				<span class="min-w-0 flex-1 text-fg">{shuffling ? 'Shuffling…' : 'Smart shuffle mixes in recommendations, marked REC.'}</span>
				<button type="button" onclick={reshuffle} disabled={shuffling} class="btn btn-ghost h-8 px-3 text-[13px]"><Icon name="refresh" size={16} />Reshuffle</button>
			</div>
		{/if}
		{#if !tracks.length}
			<EmptyState icon="queue-music" title={smart ? 'No songs match these rules yet' : 'This playlist is empty'} body={smart ? 'Change the rules, or come back once your library has more music.' : 'Find songs in Search and add them with the ⋯ menu.'}>
				{#snippet action()}
					{#if smart && owner}<button class="btn btn-secondary" onclick={() => (panel = 'rules')}><Icon name="tune" size={18} />Edit rules</button>
					{:else}<a href="/search" class="btn btn-secondary"><Icon name="search" size={18} />Find songs</a>{/if}
				{/snippet}
			</EmptyState>
		{:else if smartOn && shuffled}
			<TrackList tracks={shuffled} recommended={shuffled.map((t) => t.recommended)} {from} />
		{:else}
			<TrackList {tracks} onremove={smart ? undefined : remove} {from} />
		{/if}
	</div>

	{#if owner}
		<PlaylistDetailsSheet
			{playlist}
			{bust}
			open={panel === 'details'}
			onclose={() => (panel = 'none')}
			onsaved={(r) => {
				if (r.coverChanged) bust++;
				void fetchPlaylist(true);
			}}
		/>
		<Sheet open={panel === 'rules'} onclose={() => (panel = 'none')} title="Edit rules" width="md">
			<SmartRulesEditor class="px-6" rules={playlist.smart_rules} onsave={(r) => saveRules(playlist, r)} oncancel={() => (panel = 'none')} />
		</Sheet>
		<Sheet open={panel === 'people'} onclose={() => (panel = 'none')} title="Collaborators" width="sm">
			<div class="px-6"><Collaborators {playlist} onchange={() => fetchPlaylist(true)} /></div>
		</Sheet>
	{/if}
{/if}
